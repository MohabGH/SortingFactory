import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/stream_config.dart';

/// Error thrown when the local Wi-Fi HTTP camera server cannot bind or run.
class CameraStreamServerException implements Exception {
  const CameraStreamServerException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Callback invoked whenever browsers or AI clients connect to / disconnect
/// from the MJPEG stream.
typedef ViewerCountChangedCallback = void Function(int activeViewers);

/// Contract for hosting the live camera feed over HTTP so any browser or AI
/// client on the same Wi-Fi network can open it via URL.
abstract class CameraHttpStreamServer {
  bool get isRunning;
  String? get hostIp;
  int? get boundPort;
  int get activeViewerCount;

  String? get browserUrl;
  String? get mjpegStreamUrl;

  Future<void> start({
    required int port,
    required ViewerCountChangedCallback onViewerCountChanged,
  });

  /// Pushes a newly encoded JPEG frame to all connected MJPEG clients and
  /// updates the `/snapshot.jpg` cache. Returns how many client deliveries
  /// were initiated.
  int broadcastFrame(
    Uint8List jpegBytes, {
    required int width,
    required int height,
  });

  Future<void> stop();
}

/// Factory signature used to inject custom servers in widget tests.
typedef CameraHttpStreamServerFactory = CameraHttpStreamServer Function();

/// Resolves the phone's best LAN Wi-Fi IPv4 address.
abstract final class LocalWifiIpResolver {
  static Future<String> resolve() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? bestIp;
      var bestScore = -1;

      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (_isIgnoredTunnelOrCell(name)) continue;

        for (final addr in iface.addresses) {
          final ip = addr.address;
          final score = _scoreCandidate(name, ip);
          if (score > bestScore) {
            bestScore = score;
            bestIp = ip;
          }
        }
      }
      return bestIp ?? '127.0.0.1';
    } catch (_) {
      return '127.0.0.1';
    }
  }

  static bool _isIgnoredTunnelOrCell(String name) =>
      name.startsWith('tun') ||
      name.startsWith('tap') ||
      name.startsWith('ppp') ||
      name.startsWith('rmnet') ||
      name.startsWith('ccmni') ||
      name.startsWith('pdp');

  static int _scoreCandidate(String ifaceName, String ip) {
    var score = 0;
    if (ifaceName.contains('wlan') ||
        ifaceName.contains('wifi') ||
        ifaceName.contains('wi-fi') ||
        ifaceName.contains('en0') ||
        ifaceName.contains('ap')) {
      score += 50;
    } else if (ifaceName.contains('eth') || ifaceName.contains('en')) {
      score += 30;
    }

    if (ip.startsWith('192.168.')) {
      score += 40;
    } else if (ip.startsWith('10.')) {
      score += 30;
    } else if (_isPrivate172(ip)) {
      score += 25;
    } else if (!ip.startsWith('169.254.')) {
      score += 10;
    }
    return score;
  }

  static bool _isPrivate172(String ip) {
    if (!ip.startsWith('172.')) return false;
    final parts = ip.split('.');
    if (parts.length < 2) return false;
    final second = int.tryParse(parts[1]) ?? 0;
    return second >= 16 && second <= 31;
  }
}

/// `dart:io` HTTP server exposing:
///  * `GET /` — responsive dark-mode browser viewer page with live MJPEG stream
///  * `GET /stream` — `multipart/x-mixed-replace` MJPEG video stream for
///    browsers and OpenCV `cv2.VideoCapture(url)`
///  * `GET /snapshot.jpg` — latest single JPEG frame
///  * `GET /status` — JSON metadata (`clients`, `width`, `height`)
class IoCameraHttpStreamServer implements CameraHttpStreamServer {
  IoCameraHttpStreamServer({Future<String> Function()? ipResolver})
    : _ipResolver = ipResolver ?? LocalWifiIpResolver.resolve;

  static const String _boundary = 'frame';
  static final Uint8List _crlf = Uint8List.fromList(ascii.encode('\r\n'));

  final Future<String> Function() _ipResolver;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _requestSub;
  ViewerCountChangedCallback? _onViewerCountChanged;
  final Set<_MjpegClientSink> _clients = {};

  String? _hostIp;
  Uint8List? _latestJpeg;
  int _latestWidth = 0;
  int _latestHeight = 0;

  @override
  bool get isRunning => _server != null;

  @override
  String? get hostIp => _hostIp;

  @override
  int? get boundPort => _server?.port;

  @override
  int get activeViewerCount => _clients.length;

  @override
  String? get browserUrl {
    final ip = _hostIp;
    final port = boundPort;
    if (ip == null || port == null) return null;
    return StreamServerConfig.buildBrowserUrl(ip, port);
  }

  @override
  String? get mjpegStreamUrl {
    final ip = _hostIp;
    final port = boundPort;
    if (ip == null || port == null) return null;
    return StreamServerConfig.buildMjpegUrl(ip, port);
  }

  @override
  Future<void> start({
    required int port,
    required ViewerCountChangedCallback onViewerCountChanged,
  }) async {
    await stop();
    _onViewerCountChanged = onViewerCountChanged;

    try {
      final resolvedIp = await _ipResolver();
      final server = await HttpServer.bind(
        InternetAddress.anyIPv4,
        port,
        shared: true,
      );
      server.idleTimeout = null;
      _server = server;
      _hostIp = resolvedIp;
      _requestSub = server.listen(
        _handleRequest,
        onError: (_) {},
      );
    } on SocketException catch (e) {
      await stop();
      throw CameraStreamServerException(
        'Could not start HTTP server on port $port: ${e.message}. '
        'Try another port (e.g. 8081).',
      );
    }
  }

  void _handleRequest(HttpRequest request) {
    final response = request.response;
    response.headers.set('Access-Control-Allow-Origin', '*');

    if (request.method != 'GET' && request.method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      unawaited(response.close());
      return;
    }

    switch (request.uri.path) {
      case '/' || '/index.html':
        _serveViewerHtml(response);
      case '/stream' || '/video' || '/mjpeg':
        unawaited(_attachMjpegClient(request));
      case '/snapshot.jpg' || '/snapshot':
        _serveSnapshot(response);
      case '/status':
        _serveStatus(response);
      default:
        response.statusCode = HttpStatus.notFound;
        response.write('Not found');
        unawaited(response.close());
    }
  }

  void _serveViewerHtml(HttpResponse response) {
    final streamUrl = mjpegStreamUrl ?? '/stream';
    final snapUrl = _hostIp != null && boundPort != null
        ? StreamServerConfig.buildSnapshotUrl(_hostIp!, boundPort!)
        : '/snapshot.jpg';

    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.html;
    response.headers.set('Cache-Control', 'no-store');
    response.write(_buildViewerPageHtml(streamUrl, snapUrl));
    unawaited(response.close());
  }

  void _serveSnapshot(HttpResponse response) {
    final frame = _latestJpeg;
    if (frame == null) {
      response.statusCode = HttpStatus.serviceUnavailable;
      response.write('Waiting for first camera frame...');
      unawaited(response.close());
      return;
    }
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType('image', 'jpeg');
    response.headers.contentLength = frame.length;
    response.headers.set('Cache-Control', 'no-store, no-cache');
    response.add(frame);
    unawaited(response.close());
  }

  void _serveStatus(HttpResponse response) {
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.json;
    response.headers.set('Cache-Control', 'no-store');
    response.write(
      jsonEncode({
        'running': isRunning,
        'viewers': _clients.length,
        'width': _latestWidth,
        'height': _latestHeight,
      }),
    );
    unawaited(response.close());
  }

  Future<void> _attachMjpegClient(HttpRequest request) async {
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;
    response.persistentConnection = false;
    response.headers
      ..clear()
      ..set('Access-Control-Allow-Origin', '*')
      ..set(
        HttpHeaders.contentTypeHeader,
        'multipart/x-mixed-replace; boundary=$_boundary',
      )
      ..set(
        HttpHeaders.cacheControlHeader,
        'no-store, no-cache, must-revalidate, pre-check=0, post-check=0, max-age=0',
      )
      ..set(HttpHeaders.pragmaHeader, 'no-cache')
      ..set(HttpHeaders.expiresHeader, '0')
      ..set(HttpHeaders.connectionHeader, 'close');

    final Socket socket;
    try {
      // Detach raw TCP socket after flushing HTTP 200 headers immediately:
      //  1) Browser/OpenCV receives headers in 0 ms without waiting for frame 1
      //  2) Avoids HTTP chunked transfer-encoding overhead on MJPEG parts
      //  3) Allows enabling TCP_NODELAY directly for smooth low-latency video.
      socket = await response.detachSocket(writeHeaders: true);
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {
      return;
    }

    if (!isRunning) {
      socket.destroy();
      return;
    }

    late final _MjpegClientSink client;
    client = _MjpegClientSink(
      socket: socket,
      onClosed: () => _removeClient(client),
    );
    _clients.add(client);
    _onViewerCountChanged?.call(_clients.length);

    final initial = _latestJpeg;
    if (initial != null) {
      client.enqueue(initial);
    }
  }

  void _removeClient(_MjpegClientSink client) {
    if (_clients.remove(client)) {
      _onViewerCountChanged?.call(_clients.length);
    }
  }

  @override
  int broadcastFrame(
    Uint8List jpegBytes, {
    required int width,
    required int height,
  }) {
    _latestJpeg = jpegBytes;
    _latestWidth = width;
    _latestHeight = height;
    if (_clients.isEmpty) return 0;

    final partHeader = ascii.encode(
      '--$_boundary\r\n'
      'Content-Type: image/jpeg\r\n'
      'Content-Length: ${jpegBytes.length}\r\n\r\n',
    );
    final packet = Uint8List(
      partHeader.length + jpegBytes.length + _crlf.length,
    );
    packet.setRange(0, partHeader.length, partHeader);
    packet.setRange(
      partHeader.length,
      partHeader.length + jpegBytes.length,
      jpegBytes,
    );
    packet.setRange(
      partHeader.length + jpegBytes.length,
      packet.length,
      _crlf,
    );

    var delivered = 0;
    for (final client in _clients.toList(growable: false)) {
      client.enqueueRawPart(packet);
      delivered++;
    }
    return delivered;
  }

  @override
  Future<void> stop() async {
    final clients = _clients.toList(growable: false);
    _clients.clear();
    for (final client in clients) {
      await client.close();
    }

    final sub = _requestSub;
    _requestSub = null;
    await sub?.cancel();

    final server = _server;
    _server = null;
    _hostIp = null;
    _latestJpeg = null;
    _latestWidth = 0;
    _latestHeight = 0;

    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
    _onViewerCountChanged?.call(0);
    _onViewerCountChanged = null;
  }

  static String _buildViewerPageHtml(String streamUrl, String snapshotUrl) =>
      '''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Sorting Factory · Live Camera Stream</title>
  <style>
    :root {
      color-scheme: dark;
      --bg: #0b1114;
      --panel: #141e22;
      --border: #233339;
      --accent: #14b8a6;
      --text: #e7f0f2;
      --muted: #8ea3a9;
      --live: #ef4444;
    }
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
      background: var(--bg);
      color: var(--text);
      min-height: 100vh;
      display: flex;
      flex-direction: column;
      align-items: center;
      padding: 20px 16px;
    }
    .shell { width: 100%; max-width: 980px; display: flex; flex-direction: column; gap: 16px; }
    header {
      display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between;
      gap: 12px; background: var(--panel); border: 1px solid var(--border);
      padding: 14px 18px; border-radius: 16px;
    }
    .brand { display: flex; align-items: center; gap: 12px; }
    .dot {
      width: 10px; height: 10px; border-radius: 50%; background: var(--live);
      box-shadow: 0 0 10px var(--live);
    }
    .dot.offline { background: #f59e0b; box-shadow: none; }
    h1 { font-size: 1.05rem; font-weight: 700; }
    .meta { font-size: 0.82rem; color: var(--muted); font-family: ui-monospace, Consolas, monospace; }
    .actions { display: flex; gap: 8px; flex-wrap: wrap; }
    button, a.btn {
      background: #1d2b30; color: var(--text); border: 1px solid var(--border);
      padding: 8px 14px; border-radius: 10px; font-size: 0.85rem; font-weight: 600;
      cursor: pointer; text-decoration: none; transition: border-color 0.15s;
    }
    button:hover, a.btn:hover { border-color: var(--accent); }
    .viewport {
      background: #000; border: 1px solid var(--border); border-radius: 18px;
      overflow: hidden; display: flex; align-items: center; justify-content: center;
      min-height: 320px; max-height: 76vh; position: relative;
    }
    #stream {
      width: 100%; height: 100%; max-height: 76vh; object-fit: contain; display: block;
    }
    .endpoints {
      background: var(--panel); border: 1px solid var(--border); border-radius: 16px;
      padding: 14px 18px; display: grid; gap: 8px; font-size: 0.84rem;
    }
    code {
      color: var(--accent); font-family: ui-monospace, Consolas, monospace;
      word-break: break-all;
    }
  </style>
</head>
<body>
  <div class="shell">
    <header>
      <div class="brand">
        <span id="dot" class="dot"></span>
        <div>
          <h1>Sorting Factory · Automatic Mode Live Stream</h1>
          <div id="status" class="meta">Connecting to camera stream…</div>
        </div>
      </div>
      <div class="actions">
        <a class="btn" href="/snapshot.jpg" target="_blank" rel="noopener">Snapshot</a>
        <button type="button" onclick="toggleFullscreen()">Fullscreen</button>
      </div>
    </header>
    <div id="stage" class="viewport">
      <img id="stream" src="/stream" alt="Live camera stream" />
    </div>
    <div class="endpoints">
      <div><strong>MJPEG Stream URL (OpenCV / AI):</strong> <code>$streamUrl</code></div>
      <div><strong>Single JPEG Snapshot URL:</strong> <code>$snapshotUrl</code></div>
    </div>
  </div>
  <script>
    const img = document.getElementById('stream');
    const dot = document.getElementById('dot');
    const statusEl = document.getElementById('status');

    img.addEventListener('load', () => {
      dot.classList.remove('offline');
      const dims = img.naturalWidth ? (img.naturalWidth + '×' + img.naturalHeight) : 'LIVE';
      statusEl.textContent = 'LIVE · ' + dims;
    });

    img.addEventListener('error', () => {
      dot.classList.add('offline');
      statusEl.textContent = 'Stream paused — reconnecting…';
      setTimeout(() => { img.src = '/stream?t=' + Date.now(); }, 1000);
    });

    function toggleFullscreen() {
      const stage = document.getElementById('stage');
      if (!document.fullscreenElement) stage.requestFullscreen();
      else document.exitFullscreen();
    }
  </script>
</body>
</html>''';
}

/// Non-blocking per-viewer MJPEG writer over a detached `TCP_NODELAY` socket.
class _MjpegClientSink {
  _MjpegClientSink({required this.socket, required this.onClosed}) {
    _sub = socket.listen(
      (_) {},
      onError: (_) => _markClosed(),
      onDone: _markClosed,
      cancelOnError: true,
    );
  }

  final Socket socket;
  final void Function() onClosed;
  StreamSubscription<Uint8List>? _sub;

  Uint8List? _pendingPart;
  bool _writing = false;
  bool _closed = false;

  void enqueue(Uint8List jpegBytes) {
    final header = ascii.encode(
      '--frame\r\n'
      'Content-Type: image/jpeg\r\n'
      'Content-Length: ${jpegBytes.length}\r\n\r\n',
    );
    final part = Uint8List(header.length + jpegBytes.length + 2);
    part.setRange(0, header.length, header);
    part.setRange(header.length, header.length + jpegBytes.length, jpegBytes);
    part[part.length - 2] = 0x0D;
    part[part.length - 1] = 0x0A;
    enqueueRawPart(part);
  }

  void enqueueRawPart(Uint8List formattedPart) {
    if (_closed) return;
    // Latest-frame-wins per viewer: slow viewers drop intermediate frames
    // instead of stalling faster viewers or growing memory unboundedly.
    _pendingPart = formattedPart;
    if (!_writing) {
      unawaited(_drain());
    }
  }

  Future<void> _drain() async {
    if (_writing || _closed) return;
    _writing = true;
    try {
      while (!_closed) {
        final next = _pendingPart;
        if (next == null) break;
        _pendingPart = null;
        socket.add(next);
        await socket.flush();
      }
    } catch (_) {
      _markClosed();
    } finally {
      _writing = false;
    }
  }

  void _markClosed() {
    if (_closed) return;
    _closed = true;
    _pendingPart = null;
    _sub?.cancel();
    _sub = null;
    socket.destroy();
    onClosed();
  }

  Future<void> close() async {
    _markClosed();
  }
}
