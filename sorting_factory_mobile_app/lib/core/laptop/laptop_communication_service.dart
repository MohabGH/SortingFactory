import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../communication/communication_log.dart';
import '../communication/connection_status.dart';
import '../communication/robot_communication_service.dart';
import 'laptop_protocol.dart';

/// Contract for talking to the AI Laptop over Wi-Fi from the Monitoring Phone.
abstract class LaptopCommunicationService extends ChangeNotifier {
  CommunicationLog get log;

  ConnectionStatus get status;

  String? get statusMessage;

  bool get isConnected => status == ConnectionStatus.connected;

  String get host;
  int get port;
  String get path;

  String get endpointLabel;

  LaptopRemoteState get remoteState;

  /// Stream of parsed inbound events received from the laptop.
  Stream<LaptopInboundEvent> get events;

  /// Updates the configured endpoint without connecting yet.
  void configureEndpoint({required String host, int? port, String? path});

  /// Connects to the configured laptop WebSocket endpoint over Wi-Fi.
  Future<void> connect({String? host, int? port, String? path});

  Future<void> disconnect();

  /// Sends a text/JSON message to the laptop and records it in [log] under
  /// [LogSource.laptop].
  Future<void> sendPayload(String payload);
}

/// WebSocket client connecting the Monitoring Phone to the Laptop's always-on
/// waiting-mode server (`ws://<laptop-ip>:<port><path>`).
class WebSocketLaptopCommunicationService extends LaptopCommunicationService {
  WebSocketLaptopCommunicationService({
    required this.log,
    this.connectTimeout = const Duration(seconds: 6),
    String initialHost = '',
    int initialPort = LaptopProtocol.defaultPort,
    String initialPath = LaptopProtocol.defaultPath,
  }) : _host = initialHost,
       _port = initialPort,
       _path = initialPath;

  @override
  final CommunicationLog log;
  final Duration connectTimeout;

  final StreamController<LaptopInboundEvent> _events =
      StreamController<LaptopInboundEvent>.broadcast();

  String _host;
  int _port;
  String _path;
  ConnectionStatus _status = ConnectionStatus.disconnected;
  String? _statusMessage;
  LaptopRemoteState _remoteState = LaptopRemoteState.unknown;

  HttpClient? _httpClient;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _sub;
  bool _userClosing = false;
  bool _disposed = false;

  @override
  ConnectionStatus get status => _status;

  @override
  String? get statusMessage => _statusMessage;

  @override
  String get host => _host;

  @override
  int get port => _port;

  @override
  String get path => _normalizedPath(_path);

  @override
  String get endpointLabel {
    final cleanHost = _host.trim().isEmpty ? '<laptop-ip>' : _host.trim();
    return Uri(
      scheme: 'ws',
      host: cleanHost,
      port: _port,
      path: path,
    ).toString();
  }

  @override
  LaptopRemoteState get remoteState => _remoteState;

  @override
  Stream<LaptopInboundEvent> get events => _events.stream;

  static String _normalizedPath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '/';
    return trimmed.startsWith('/') ? trimmed : '/$trimmed';
  }

  /// Validates a hostname or IPv4 address for the Laptop Wi-Fi connection form.
  static String? validateHost(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return 'Enter laptop IP';
    if (value.contains(' ') || value.contains('://') || value.contains('/')) {
      return 'Host/IP only (e.g. 192.168.1.10)';
    }
    final parsed = Uri.tryParse('ws://$value:80');
    if (parsed == null || parsed.host.isEmpty) return 'Invalid IP or host';
    return null;
  }

  /// Validates a TCP port (`1–65535`).
  static String? validatePort(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return 'Required';
    final p = int.tryParse(value);
    if (p == null || p < 1 || p > 65535) return '1–65535';
    return null;
  }

  @override
  void configureEndpoint({required String host, int? port, String? path}) {
    _host = host.trim();
    if (port != null) _port = port;
    if (path != null) _path = path;
    _notifySafely();
  }

  @override
  Future<void> connect({String? host, int? port, String? path}) async {
    if (_status == ConnectionStatus.connecting || _disposed) return;
    if (host != null) _host = host.trim();
    if (port != null) _port = port;
    if (path != null) _path = path;

    final hostError = validateHost(_host);
    if (hostError != null) {
      _status = ConnectionStatus.disconnected;
      _statusMessage = hostError;
      log.error('Laptop connection aborted: $hostError', source: LogSource.laptop);
      _notifySafely();
      return;
    }

    await _closeSocket(silent: true);
    _userClosing = false;
    _status = ConnectionStatus.connecting;
    _statusMessage = 'Connecting to $endpointLabel…';
    log.info('Connecting to laptop at $endpointLabel…', source: LogSource.laptop);
    _notifySafely();

    try {
      final client =
          HttpOverrides.runWithHttpOverrides(
              () => HttpClient(),
              _DirectLaptopHttpOverrides(),
            )
            ..connectionTimeout = connectTimeout
            ..findProxy = ((_) => 'DIRECT')
            ..connectionFactory =
                (Uri uri, String? proxyHost, int? proxyPort) async {
                  final task = await Socket.startConnect(uri.host, uri.port);
                  final sockFuture = task.socket.then((sock) {
                    sock.setOption(SocketOption.tcpNoDelay, true);
                    return sock;
                  });
                  return ConnectionTask.fromSocket(sockFuture, task.cancel);
                };
      _httpClient = client;

      final ws = await WebSocket.connect(
        endpointLabel,
        compression: CompressionOptions.compressionOff,
        customClient: client,
      ).timeout(connectTimeout);

      if (_disposed) {
        await ws.close();
        client.close(force: true);
        return;
      }

      ws.pingInterval = const Duration(seconds: 5);
      _socket = ws;
      _status = ConnectionStatus.connected;
      _remoteState = LaptopRemoteState.waiting;
      _statusMessage = 'Connected ($endpointLabel)';
      log.info('Connected to laptop ($endpointLabel).', source: LogSource.laptop);

      _sub = ws.listen(
        _onRawMessage,
        onError: _onSocketError,
        onDone: _onSocketDone,
        cancelOnError: true,
      );
      _notifySafely();
    } on TimeoutException {
      await _closeSocket(silent: true);
      _status = ConnectionStatus.disconnected;
      _statusMessage = 'Timed out reaching $endpointLabel.';
      log.error(
        'Timed out connecting to laptop at $endpointLabel.',
        source: LogSource.laptop,
      );
      _notifySafely();
    } catch (e) {
      await _closeSocket(silent: true);
      _status = ConnectionStatus.disconnected;
      _statusMessage = 'Could not connect: ${_describe(e)}';
      log.error(
        'Laptop connection failed: ${_describe(e)}',
        source: LogSource.laptop,
      );
      _notifySafely();
    }
  }

  void _onRawMessage(dynamic raw) {
    if (_disposed) return;
    final String text;
    if (raw is String) {
      text = raw.trim();
    } else if (raw is List<int>) {
      text = utf8.decode(raw, allowMalformed: true).trim();
    } else {
      return;
    }
    if (text.isEmpty) return;

    log.received(text, source: LogSource.laptop);
    final parsed = LaptopProtocol.parseInbound(text);
    if (parsed is LaptopStatusEvent) {
      _remoteState = parsed.state;
      if (parsed.message != null && parsed.message!.isNotEmpty) {
        _statusMessage = parsed.message;
      }
      _notifySafely();
    }
    if (!_events.isClosed) {
      _events.add(parsed);
    }
  }

  void _onSocketError(Object error) {
    if (_userClosing || _disposed) return;
    final detail = _describe(error);
    unawaited(_closeSocket(silent: true));
    _status = ConnectionStatus.disconnected;
    _remoteState = LaptopRemoteState.unknown;
    _statusMessage = 'Connection error: $detail';
    log.error('Laptop link error: $detail', source: LogSource.laptop);
    _notifySafely();
  }

  void _onSocketDone() {
    if (_userClosing || _disposed) return;
    final wasConnected = _status == ConnectionStatus.connected;
    unawaited(_closeSocket(silent: true));
    _status = ConnectionStatus.disconnected;
    _remoteState = LaptopRemoteState.unknown;
    _statusMessage = 'Laptop closed the connection.';
    if (wasConnected) {
      log.error('Laptop disconnected.', source: LogSource.laptop);
    }
    _notifySafely();
  }

  @override
  Future<void> disconnect() async {
    final wasConnected = _status == ConnectionStatus.connected;
    await _closeSocket(silent: false);
    _status = ConnectionStatus.disconnected;
    _remoteState = LaptopRemoteState.unknown;
    _statusMessage = null;
    if (wasConnected) {
      log.info('Disconnected from laptop.', source: LogSource.laptop);
    }
    _notifySafely();
  }

  Future<void> _closeSocket({required bool silent}) async {
    if (!silent) _userClosing = true;
    final sub = _sub;
    _sub = null;
    await sub?.cancel();

    final ws = _socket;
    _socket = null;
    if (ws != null) {
      try {
        await ws.close().timeout(const Duration(seconds: 1));
      } catch (_) {}
    }

    final client = _httpClient;
    _httpClient = null;
    client?.close(force: true);
  }

  @override
  Future<void> sendPayload(String payload) async {
    final trimmed = payload.trim();
    if (trimmed.isEmpty) {
      throw const CommunicationException('Nothing to send to laptop.');
    }
    final ws = _socket;
    if (!isConnected || ws == null || ws.readyState != WebSocket.open) {
      const msg = 'Not connected to the laptop.';
      log.error('$msg "$trimmed" was not sent.', source: LogSource.laptop);
      throw const CommunicationException(msg);
    }

    log.sent(trimmed, source: LogSource.laptop);
    try {
      ws.add(trimmed);
    } catch (e) {
      final detail = _describe(e);
      log.error('Send to laptop failed: $detail', source: LogSource.laptop);
      throw CommunicationException('Send to laptop failed: $detail');
    }
  }

  static String _describe(Object e) => switch (e) {
    SocketException(:final message) => message,
    WebSocketException(:final message) => message,
    HttpException(:final message) => message,
    CommunicationException(:final message) => message,
    _ => e.toString(),
  };

  void _notifySafely() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _userClosing = true;
    _sub?.cancel();
    _socket?.close();
    _httpClient?.close(force: true);
    _events.close();
    super.dispose();
  }
}

class _DirectLaptopHttpOverrides extends HttpOverrides {}
