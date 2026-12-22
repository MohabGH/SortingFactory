import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'communication_log.dart';
import 'connection_status.dart';
import 'robot_command.dart';
import 'robot_communication_service.dart';
import 'sfra_protocol.dart';
import 'sfra_session.dart';

/// Platform channel abstraction for Bluetooth Classic RFCOMM SPP so
/// [BluetoothSerialCommunicationService] can be unit-tested without hardware.
abstract class BluetoothSerialPlatform {
  bool get isPlatformSupported;

  Stream<Map<Object?, Object?>> get events;

  Future<String> getAdapterState();

  Future<void> requestEnable();

  Future<void> startScan({required Duration timeout});

  Future<void> stopScan();

  Future<Map<Object?, Object?>> connect(String address);

  Future<void> disconnect();

  Future<void> write(Uint8List bytes);
}

/// Default Android implementation backed by `ClassicBluetoothSppPlugin.kt`.
class MethodChannelBluetoothSerialPlatform implements BluetoothSerialPlatform {
  static const MethodChannel _methods = MethodChannel(
    'com.example.sorting_factory_mobile_app/bt_serial/methods',
  );
  static const EventChannel _events = EventChannel(
    'com.example.sorting_factory_mobile_app/bt_serial/events',
  );

  @override
  bool get isPlatformSupported => !kIsWeb && Platform.isAndroid;

  @override
  Stream<Map<Object?, Object?>> get events => _events
      .receiveBroadcastStream()
      .where((event) => event is Map)
      .cast<Map<Object?, Object?>>();

  @override
  Future<String> getAdapterState() async {
    if (!isPlatformSupported) return 'unsupported';
    final state = await _methods.invokeMethod<String>('getAdapterState');
    return state ?? 'unknown';
  }

  @override
  Future<void> requestEnable() async {
    await _methods.invokeMethod<bool>('requestEnable');
  }

  @override
  Future<void> startScan({required Duration timeout}) async {
    await _methods.invokeMethod<bool>('startScan', {
      'timeoutMs': timeout.inMilliseconds,
    });
  }

  @override
  Future<void> stopScan() async {
    await _methods.invokeMethod<bool>('stopScan');
  }

  @override
  Future<Map<Object?, Object?>> connect(String address) async {
    final res = await _methods.invokeMethod<Map<Object?, Object?>>('connect', {
      'address': address,
    });
    return res ?? const {};
  }

  @override
  Future<void> disconnect() async {
    await _methods.invokeMethod<bool>('disconnect');
  }

  @override
  Future<void> write(Uint8List bytes) async {
    await _methods.invokeMethod<bool>('write', {'bytes': bytes});
  }
}

/// Talks to `Esp32-code/main.ino` over Bluetooth Classic Serial (RFCOMM SPP).
///
/// * Lists paired Bluetooth Classic devices immediately and runs active
///   discovery for nearby `SFRA_ESP` boards.
/// * Connects via standard SPP UUID (`00001101-0000-1000-8000-00805F9B34FB`).
/// * Sends `\r\n`-terminated ASCII commands (so `main.ino`'s `readBTData()`
///   completes each command immediately without waiting for `BT_RX_TIMEOUT`)
///   and feeds incoming bytes into [SfraSession].
class BluetoothSerialCommunicationService extends ScanningCommunicationService {
  BluetoothSerialCommunicationService({
    CommunicationLog? log,
    BluetoothSerialPlatform? platform,
    this.scanTimeout = const Duration(seconds: 10),
    this.connectTimeout = const Duration(seconds: 15),
    bool lazyInit = false,
  }) : log = log ?? CommunicationLog(),
       _ownsLog = log == null,
       _platform = platform ?? MethodChannelBluetoothSerialPlatform() {
    _session.addListener(notifyListeners);
    if (!lazyInit) {
      ensureInitialized();
    }
  }

  final Duration scanTimeout;
  final Duration connectTimeout;
  final BluetoothSerialPlatform _platform;
  final bool _ownsLog;
  bool _initialized = false;

  @override
  final CommunicationLog log;
  late final SfraSession _session = SfraSession(log: log);

  bool _supported = true;
  String _adapterState = 'unknown';
  bool _isScanning = false;
  bool _connecting = false;
  bool _ready = false;
  bool _onlyRobotsFilter = true;
  bool _disposed = false;

  final Map<String, DiscoveredDevice> _found = {};
  List<DiscoveredDevice>? _cachedDevices;
  Timer? _scanNotifyTimer;
  Completer<DiscoveredDevice?>? _robotSearch;
  ConnectedDeviceInfo? _connectedDevice;
  DiscoveredDevice? _lastDevice;
  StreamSubscription<Map<Object?, Object?>>? _eventSub;

  @override
  String get transportName => 'Bluetooth Serial (Classic SPP)';

  bool get _adapterUsable =>
      _supported && (_adapterState == 'on' || _adapterState == 'unknown');

  @override
  ConnectionStatus get status {
    if (!_adapterUsable) return ConnectionStatus.unavailable;
    if (_ready) return ConnectionStatus.connected;
    if (_connecting) return ConnectionStatus.connecting;
    if (_isScanning) return ConnectionStatus.scanning;
    return ConnectionStatus.disconnected;
  }

  @override
  String? get statusMessage {
    if (!_supported) {
      return 'Bluetooth Serial (Classic SPP) is supported on Android devices.';
    }
    return switch (_adapterState) {
      'off' || 'turningOff' => 'Bluetooth is turned off.',
      'turningOn' => 'Bluetooth is turning on…',
      'unauthorized' =>
        'Bluetooth permission denied. Allow "Nearby devices" in system settings.',
      'unsupported' => 'Bluetooth is not available on this device.',
      _ when _ready => null,
      _ when _connecting => 'Opening Bluetooth Serial (SPP) socket…',
      _ when _isScanning => 'Searching for ${SfraProtocol.deviceName}…',
      _ => null,
    };
  }

  @override
  RobotActivity get activity => _session.activity;

  @override
  RobotMode get robotMode => _session.mode;

  @override
  bool get modeChangePending => _session.modeChangePending;

  @override
  int? get emergencySecondsRemaining => _session.emergencySecondsRemaining;

  @override
  ConnectedDeviceInfo? get connectedDevice => _ready ? _connectedDevice : null;

  @override
  bool get isScanning => _isScanning;

  @override
  List<DiscoveredDevice> get discoveredDevices {
    final cached = _cachedDevices;
    if (cached != null) return cached;
    final sorted = _found.values.toList()
      ..sort((a, b) {
        if (a.isRobot != b.isRobot) return a.isRobot ? -1 : 1;
        if (a.isPaired != b.isPaired) return a.isPaired ? -1 : 1;
        return b.rssi.compareTo(a.rssi);
      });
    final frozen = List<DiscoveredDevice>.unmodifiable(sorted);
    _cachedDevices = frozen;
    return frozen;
  }

  @override
  bool get canEnableAdapter => _supported && _platform.isPlatformSupported;

  @override
  void ensureInitialized() {
    if (_initialized || _disposed) return;
    _initialized = true;
    unawaited(_init());
  }

  Future<void> _init() async {
    if (!_platform.isPlatformSupported) {
      _supported = false;
      notifyListeners();
      return;
    }
    try {
      _eventSub = _platform.events.listen(
        _onPlatformEvent,
        onError: (Object e) => log.error('Bluetooth Serial event error: $e'),
      );
      final state = await _platform.getAdapterState();
      if (_disposed) return;
      if (state == 'unsupported') {
        _supported = false;
      } else {
        _adapterState = state;
      }
    } on MissingPluginException {
      _supported = false;
    } catch (_) {
      _supported = false;
    }
    notifyListeners();
  }

  void _onPlatformEvent(Map<Object?, Object?> event) {
    if (_disposed) return;
    final type = event['type'] as String?;
    switch (type) {
      case 'adapterState':
        _handleAdapterState((event['state'] as String?) ?? 'unknown');
      case 'scanState':
        final scanning = (event['scanning'] as bool?) ?? false;
        if (_isScanning != scanning) {
          _isScanning = scanning;
          if (!scanning) _completeRobotSearch(null);
          notifyListeners();
        }
      case 'scanDevice':
        _handleDiscoveredDevice(event);
      case 'rxBytes':
        final raw = event['bytes'];
        if (raw is Uint8List) {
          _session.addBytes(raw);
        } else if (raw is List<int>) {
          _session.addBytes(raw);
        }
      case 'disconnected':
        final reason = event['reason'] as String?;
        _handleRemoteDisconnect(reason);
    }
  }

  void _handleAdapterState(String state) {
    final previous = _adapterState;
    _adapterState = state;
    if (state == 'off' && previous != 'off' && previous != 'unknown') {
      log.info('Bluetooth turned off.');
      if (_ready) _handleRemoteDisconnect('Bluetooth turned off');
    } else if (state == 'on' &&
        (previous == 'off' || previous == 'turningOn')) {
      log.info('Bluetooth turned on.');
    }
    notifyListeners();
  }

  void _handleDiscoveredDevice(Map<Object?, Object?> event) {
    final id = (event['id'] as String?) ?? '';
    if (id.isEmpty) return;
    final name = (event['name'] as String?) ?? '';
    final rssi = (event['rssi'] as int?) ?? -60;
    final bonded = (event['bonded'] as bool?) ?? false;
    final isRobot = name == SfraProtocol.deviceName;

    if (_onlyRobotsFilter && !isRobot) return;

    final device = DiscoveredDevice(
      id: id,
      name: name,
      rssi: rssi,
      isRobot: isRobot,
      isPaired: bonded,
    );
    final prev = _found[id];
    _found[id] = device;
    _cachedDevices = null;

    if (isRobot) {
      _completeRobotSearch(device);
    }

    if (isRobot ||
        prev == null ||
        prev.name != device.name ||
        prev.isPaired != device.isPaired) {
      _scanNotifyTimer?.cancel();
      _scanNotifyTimer = null;
      notifyListeners();
    } else if ((prev.rssi - device.rssi).abs() >= 3 &&
        _scanNotifyTimer == null) {
      _scanNotifyTimer = Timer(const Duration(milliseconds: 250), () {
        _scanNotifyTimer = null;
        notifyListeners();
      });
    }
  }

  void _completeRobotSearch(DiscoveredDevice? device) {
    final search = _robotSearch;
    if (search != null && !search.isCompleted) {
      search.complete(device);
    }
  }

  @override
  Future<void> enableAdapter() async {
    if (!canEnableAdapter) return;
    try {
      await _platform.requestEnable();
    } on PlatformException catch (e) {
      log.error('Could not turn Bluetooth on: ${e.message ?? e.code}');
    }
  }

  bool _ensureRadio(String action) {
    if (_adapterUsable) return true;
    log.error('Cannot $action: ${statusMessage ?? 'Bluetooth unavailable.'}');
    return false;
  }

  @override
  Future<void> startScan({bool onlyRobots = true}) async {
    ensureInitialized();
    if (!_ensureRadio('scan')) return;
    _onlyRobotsFilter = onlyRobots;
    _scanNotifyTimer?.cancel();
    _scanNotifyTimer = null;
    _found.clear();
    _cachedDevices = const [];
    notifyListeners();
    try {
      await _platform.startScan(timeout: scanTimeout);
    } on PlatformException catch (e) {
      if (e.code == 'PERMISSION_DENIED') {
        _adapterState = 'unauthorized';
        notifyListeners();
      }
      log.error('Serial scan failed: ${e.message ?? e.code}');
      _completeRobotSearch(null);
    }
  }

  @override
  Future<void> stopScan() async {
    _scanNotifyTimer?.cancel();
    _scanNotifyTimer = null;
    try {
      await _platform.stopScan();
    } catch (_) {}
    if (_isScanning) {
      _isScanning = false;
      notifyListeners();
    }
  }

  Future<DiscoveredDevice?> _searchRobot() async {
    log.info('Searching for ${SfraProtocol.deviceName} (Bluetooth Serial)…');
    final search = _robotSearch = Completer<DiscoveredDevice?>();
    await startScan(onlyRobots: true);
    // If paired, `_handleDiscoveredDevice` may have already completed `search`.
    final found = await search.future.timeout(
      scanTimeout + const Duration(seconds: 2),
      onTimeout: () => null,
    );
    _robotSearch = null;
    return found;
  }

  @override
  Future<void> connect() async {
    ensureInitialized();
    if (_ready || _connecting) return;
    if (!_ensureRadio('connect')) return;

    final remembered = _lastDevice;
    if (remembered != null) {
      await connectTo(remembered);
      if (_ready || _disposed) return;
      _lastDevice = null;
    }

    final target =
        _found.values.where((d) => d.isRobot).firstOrNull ??
        await _searchRobot();
    if (_disposed) return;
    if (target == null) {
      log.error(
        '${SfraProtocol.deviceName} not found over Bluetooth Serial. '
        'Make sure the ESP32 is running main.ino and is powered on (or pair '
        'it in Android Bluetooth settings).',
      );
      await stopScan();
      return;
    }
    await connectTo(target);
  }

  @override
  Future<void> connectTo(DiscoveredDevice device) async {
    if (_connecting) return;
    if (!_ensureRadio('connect')) return;
    if (_ready) {
      if (_connectedDevice?.id == device.id) return;
      await disconnect();
    }

    _connecting = true;
    notifyListeners();
    await stopScan();

    log.info(
      'Connecting to ${device.displayName} (${device.id}) via SPP…',
    );

    try {
      // Start session before socket opens so an immediate `SORT_RESUMED` line
      // from `main.ino` is captured cleanly.
      _session.start();
      final info = await _platform
          .connect(device.id)
          .timeout(connectTimeout);
      if (_disposed) {
        await _platform.disconnect();
        return;
      }

      final resolvedName = (info['name'] as String?)?.trim() ?? '';
      final name = resolvedName.isNotEmpty
          ? resolvedName
          : (device.name.isNotEmpty ? device.name : SfraProtocol.deviceName);

      _connectedDevice = ConnectedDeviceInfo(name: name, id: device.id);
      _lastDevice = device;
      _ready = true;
      log.info('Connected to $name via Bluetooth Serial.');
    } catch (e) {
      if (_disposed) return;
      _session.stop();
      _ready = false;
      _connectedDevice = null;
      log.error('Serial connection failed: ${_describeError(e)}');
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  @override
  Future<void> disconnect() async {
    if (!_ready && !_connecting) return;
    try {
      await _platform.disconnect();
    } catch (e) {
      log.error('Disconnect failed: ${_describeError(e)}');
    }
    final wasReady = _ready;
    _ready = false;
    _connectedDevice = null;
    _session.stop();
    if (wasReady) log.info('Disconnected.');
    notifyListeners();
  }

  void _handleRemoteDisconnect(String? reason) {
    if (!_ready) return;
    _ready = false;
    _connectedDevice = null;
    _session.stop();
    if (reason == null || reason.isEmpty) {
      log.info('Disconnected.');
    } else {
      log.error('Connection lost: $reason');
    }
    notifyListeners();
  }

  @override
  Future<void> send(RobotCommand command) async {
    final text = SfraProtocol.encode(command);
    if (text.isEmpty) {
      throw const CommunicationException('Nothing to send.');
    }
    if (!_ready) {
      const message = 'Not connected to the robot.';
      log.error('$message "$text" was not sent.');
      throw const CommunicationException(message);
    }
    if (text.codeUnits.any((c) => c < 32 || c > 126)) {
      const message = 'Only plain ASCII text can be sent.';
      log.error('$message "$text" was not sent.');
      throw const CommunicationException(message);
    }

    // Append `\r\n` so `main.ino`'s `readBTData()` finishes the command
    // immediately without waiting for the 30 ms `BT_RX_TIMEOUT`.
    final bytes = Uint8List.fromList(ascii.encode('$text\r\n'));
    _session.willSend(text);
    try {
      await _platform.write(bytes);
    } catch (e) {
      final reason = _describeError(e);
      _session.sendFailed(reason);
      throw CommunicationException('Send failed: $reason');
    }
  }

  static String _describeError(Object error) => switch (error) {
    PlatformException(:final message, :final code) => message ?? code,
    CommunicationException(:final message) => message,
    TimeoutException() => 'timed out',
    _ => error.toString(),
  };

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _scanNotifyTimer?.cancel();
    _scanNotifyTimer = null;
    _eventSub?.cancel();
    _completeRobotSearch(null);
    if (_ready) unawaited(_platform.disconnect().catchError((Object _) {}));
    _session
      ..removeListener(notifyListeners)
      ..dispose();
    if (_ownsLog) log.dispose();
    super.dispose();
  }
}
