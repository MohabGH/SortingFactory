import 'dart:async';

import 'package:flutter/widgets.dart';

import '../communication/communication_log.dart';
import '../communication/connection_status.dart';
import '../communication/robot_command.dart';
import '../communication/robot_communication_service.dart';
import '../communication/sfra_protocol.dart';
import '../navigation/app_page_id.dart';
import '../robot/sort_item.dart';
import 'laptop_communication_service.dart';
import 'laptop_protocol.dart';

/// Selects how the Monitoring Phone commands the ESP32 during Automatic Mode:
///  * [legacyManualSort] (`app-release.apk`, `--dart-define=AUTO_ESP_PROTOCOL=legacy`):
///    switches ESP32 to `MODE_MANUAL_SORT` (`M` -> `2`) and sends single-letter
///    commands (`R/B/G`, `S/T/C`, `P/L/Z`) compatible with `main.ino`.
///  * [nativeAutoWithCoordinates] (`app-release2.apk`, default / `auto_xy`):
///    switches ESP32 to `MODE:AUTO` (`A`) and sends `<Letter>,<X>,<Y>` packets.
enum AutoEspDispatchProfile {
  legacyManualSort(RobotMode.manualSort),
  nativeAutoWithCoordinates(RobotMode.auto);

  const AutoEspDispatchProfile(this.requiredEspMode);

  final RobotMode requiredEspMode;

  static AutoEspDispatchProfile fromEnvironment() {
    const raw = String.fromEnvironment('AUTO_ESP_PROTOCOL');
    if (raw == 'legacy') {
      return AutoEspDispatchProfile.legacyManualSort;
    }
    return AutoEspDispatchProfile.nativeAutoWithCoordinates;
  }
}

/// High-level phase of the Monitoring Phone's automatic sorting loop.
enum AutoCyclePhase {
  idle('Idle (Laptop waiting)'),
  awaitingReady('Preparing connections…'),
  waitingForClassification('Waiting for AI classification…'),
  sortingOnEsp('ESP32 sorting object…'),
  pausedEmergency('Emergency stop active');

  const AutoCyclePhase(this.label);

  final String label;
}

/// Outcome state of one AI classification handled during Automatic Mode.
enum AutoDispatchOutcome {
  sorting('Sorting…'),
  completed('Sorted'),
  skipped('Skipped');

  const AutoDispatchOutcome(this.label);

  final String label;
}

/// Record of a single AI classification event displayed on the Monitoring Phone.
@immutable
class AutoClassifiedRecord {
  const AutoClassifiedRecord({
    required this.timestamp,
    required this.mode,
    required this.item,
    this.coordinate,
    this.confidence,
    required this.outcome,
    this.note,
  });

  final DateTime timestamp;
  final AutoClassificationMode mode;
  final SortItem item;
  final GridCoordinate? coordinate;
  final double? confidence;
  final AutoDispatchOutcome outcome;
  final String? note;

  AutoClassifiedRecord copyWith({
    AutoDispatchOutcome? outcome,
    String? note,
  }) => AutoClassifiedRecord(
    timestamp: timestamp,
    mode: mode,
    item: item,
    coordinate: coordinate,
    confidence: confidence,
    outcome: outcome ?? this.outcome,
    note: note ?? this.note,
  );
}

/// Orchestrates the Monitoring Phone handshake between the **Laptop AI** and
/// the **ESP32 Robotic Arm**:
///
///  1. Entering Shape, Color, or Material switches the ESP32 into `MODE:AUTO`
///     (`A`) and sends `select_mode` to the Laptop.
///  2. Receiving a classification (+ grid coordinate) from the Laptop sends:
///     * `AutoSortCommand(item, x, y)` (`<Letter>,<X>,<Y>`) to the ESP32
///     * `sort_started` to the Laptop.
///  3. Receiving `SORT_DONE` from the ESP32 sends `sort_finished` to the Laptop.
///  4. Exiting the mode sends `0` to return the ESP32 to `STANDBY` and
///     `stop_mode` to return the Laptop to Waiting Mode.
class AutoSortingCoordinator extends ChangeNotifier {
  AutoSortingCoordinator({
    required this.espService,
    required this.laptopService,
    AutoEspDispatchProfile? espProfile,
  }) : espProfile = espProfile ?? AutoEspDispatchProfile.fromEnvironment() {
    espService.addListener(_onDevicesChanged);
    laptopService.addListener(_onDevicesChanged);
    _laptopSub = laptopService.events.listen(_onLaptopEvent);
    _wasLaptopConnected = laptopService.isConnected;
    _lastProcessedLogCount = espService.log.totalCount;
    espService.log.addListener(_onLogChanged);
  }

  final RobotCommunicationService espService;
  final LaptopCommunicationService laptopService;
  final AutoEspDispatchProfile espProfile;

  RobotMode get requiredEspMode => espProfile.requiredEspMode;

  StreamSubscription<LaptopInboundEvent>? _laptopSub;
  AutoClassificationMode? _activeMode;
  SortItem? _activeSortingItem;
  String? _lastNotice;
  final List<AutoClassifiedRecord> _history = [];

  bool _awaitingEspSortCompletion = false;
  bool _modeSentForCurrentSession = false;
  bool _wasLaptopConnected = false;
  int _lastProcessedLogCount = 0;
  bool _disposed = false;

  AutoClassificationMode? get activeMode => _activeMode;

  SortItem? get activeSortingItem => _activeSortingItem;

  String? get lastNotice => _lastNotice;

  List<AutoClassifiedRecord> get history => List.unmodifiable(_history);

  AutoClassifiedRecord? get latestRecord =>
      _history.isEmpty ? null : _history.first;

  int get completedSortCount => _history
      .where((r) => r.outcome == AutoDispatchOutcome.completed)
      .length;

  AutoCyclePhase get phase {
    if (_activeMode == null) return AutoCyclePhase.idle;
    if (espService.activity == RobotActivity.emergency) {
      return AutoCyclePhase.pausedEmergency;
    }
    if (_awaitingEspSortCompletion ||
        espService.activity == RobotActivity.sorting) {
      return AutoCyclePhase.sortingOnEsp;
    }
    final espReady =
        espService.isConnected &&
        espService.robotMode == requiredEspMode &&
        !espService.modeChangePending;
    if (!laptopService.isConnected || !espReady) {
      return AutoCyclePhase.awaitingReady;
    }
    return AutoCyclePhase.waitingForClassification;
  }

  /// Syncs the active classification mode with the current [AppPageId].
  void syncWithPage(AppPageId pageId) {
    final targetMode = switch (pageId) {
      AppPageId.autoShapeMode => AutoClassificationMode.shape,
      AppPageId.autoColorMode => AutoClassificationMode.color,
      AppPageId.autoMaterialMode => AutoClassificationMode.material,
      _ => null,
    };

    if (targetMode == _activeMode) return;
    if (targetMode == null) {
      unawaited(exitActiveMode());
    } else {
      unawaited(activateMode(targetMode));
    }
  }

  /// Activates [mode] and sends the mode-selection signal to the Laptop.
  Future<void> activateMode(AutoClassificationMode mode) async {
    if (_disposed) return;
    _activeMode = mode;
    _activeSortingItem = null;
    _awaitingEspSortCompletion = false;
    _modeSentForCurrentSession = false;
    _lastNotice = null;
    _notifySafely();

    await _sendActiveModeToLaptopIfConnected();
  }

  /// Re-sends the active mode signal manually if the user wants to re-trigger
  /// the Laptop AI model.
  Future<void> resendActiveMode() async {
    _modeSentForCurrentSession = false;
    await _sendActiveModeToLaptopIfConnected();
  }

  /// Exits the active automatic mode and tells the Laptop to stop its model
  /// and return to Waiting Mode.
  Future<void> exitActiveMode() async {
    final previous = _activeMode;
    if (previous == null) return;

    _activeMode = null;
    _activeSortingItem = null;
    _awaitingEspSortCompletion = false;
    _modeSentForCurrentSession = false;
    _lastNotice = null;
    _notifySafely();

    if (laptopService.isConnected) {
      try {
        await laptopService.sendPayload(LaptopProtocol.encodeStopMode());
      } on CommunicationException {
        // Already logged by laptopService.
      }
    }
  }

  void clearHistory() {
    if (_history.isEmpty) return;
    _history.clear();
    _notifySafely();
  }

  Future<void> _sendActiveModeToLaptopIfConnected() async {
    final mode = _activeMode;
    if (mode == null || _modeSentForCurrentSession || !laptopService.isConnected) {
      return;
    }
    try {
      await laptopService.sendPayload(LaptopProtocol.encodeSelectMode(mode));
      _modeSentForCurrentSession = true;
      _lastNotice = 'Sent ${mode.title} to laptop — waiting for detections.';
    } on CommunicationException catch (e) {
      _lastNotice = e.message;
    }
    _notifySafely();
  }

  void _onDevicesChanged() {
    if (_disposed) return;
    final connectedNow = laptopService.isConnected;
    if (connectedNow && !_wasLaptopConnected && _activeMode != null) {
      _modeSentForCurrentSession = false;
      unawaited(_sendActiveModeToLaptopIfConnected());
    }
    _wasLaptopConnected = connectedNow;
    _notifySafely();
  }

  void _onLaptopEvent(LaptopInboundEvent event) {
    if (_disposed) return;
    switch (event) {
      case LaptopStatusEvent(:final state, :final message):
        if (message != null && message.isNotEmpty) {
          _lastNotice = message;
        } else if (state == LaptopRemoteState.modelReady &&
            _activeMode != null) {
          _lastNotice =
              'Laptop ${_activeMode!.shortLabel} AI model is active.';
        }
        _notifySafely();
      case LaptopClassificationEvent(:final result):
        unawaited(_handleClassification(result));
      case LaptopUnknownEvent():
        break;
    }
  }

  Future<void> _handleClassification(LaptopClassificationResult result) async {
    final mode = _activeMode;
    if (mode == null) {
      laptopService.log.info(
        'Ignored classification (${result.item.label}) because no automatic '
        'mode is active.',
        source: LogSource.laptop,
      );
      return;
    }

    if (!mode.acceptsItem(result.item)) {
      final msg =
          'Ignored ${result.item.label} (${result.item.code}) — not a '
          '${mode.shortLabel.toLowerCase()} class.';
      _lastNotice = msg;
      _pushRecord(
        mode: mode,
        result: result,
        outcome: AutoDispatchOutcome.skipped,
        note: 'Wrong category for ${mode.title}',
      );
      laptopService.log.info(msg, source: LogSource.laptop);
      _notifySafely();
      return;
    }

    if (_awaitingEspSortCompletion || espService.activity.isBusy) {
      _lastNotice =
          'Ignored ${result.item.label} while ESP32 is still busy sorting.';
      _notifySafely();
      return;
    }

    final blockReason = _checkEspUnavailableReason();
    if (blockReason != null) {
      _lastNotice = blockReason;
      _pushRecord(
        mode: mode,
        result: result,
        outcome: AutoDispatchOutcome.skipped,
        note: blockReason,
      );
      _notifySafely();
      return;
    }

    // 1. Record classification + coordinate and command ESP32 according to profile.
    final coord = result.coordinate ?? const GridCoordinate(x: 0, y: 0);
    final RobotCommand espCmd = switch (espProfile) {
      AutoEspDispatchProfile.legacyManualSort => SortCommand(result.item),
      AutoEspDispatchProfile.nativeAutoWithCoordinates => AutoSortCommand(
        item: result.item,
        x: coord.x,
        y: coord.y,
      ),
    };
    _pushRecord(
      mode: mode,
      result: result,
      outcome: AutoDispatchOutcome.sorting,
    );
    _activeSortingItem = result.item;
    _awaitingEspSortCompletion = true;
    final coordLabel = result.coordinate != null
        ? ' at ${result.coordinate!.display}'
        : '';
    _lastNotice =
        'Classified ${result.item.label}$coordLabel → '
        'Sent ${SfraProtocol.encode(espCmd)} (Bin ${result.item.bin})…';
    _notifySafely();

    try {
      await espService.send(espCmd);
    } on CommunicationException catch (e) {
      _awaitingEspSortCompletion = false;
      _activeSortingItem = null;
      _updateLatestRecord(
        outcome: AutoDispatchOutcome.skipped,
        note: 'ESP32 send failed: ${e.message}',
      );
      _lastNotice = 'Could not send sort command to ESP32: ${e.message}';
      _notifySafely();
      return;
    }

    // 2. Immediately notify the Laptop that the ESP32 has started sorting.
    if (laptopService.isConnected) {
      try {
        await laptopService.sendPayload(
          LaptopProtocol.encodeSortStarted(
            result.item,
            mode: mode,
            coordinate: coord,
          ),
        );
      } on CommunicationException {
        // Logged by laptopService.
      }
    }
  }

  String? _checkEspUnavailableReason() {
    if (!espService.isConnected) {
      return 'ESP32 is not connected — connect via Bluetooth first.';
    }
    if (espService.activity == RobotActivity.emergency) {
      return 'ESP32 is in Emergency Stop — clear emergency first.';
    }
    if (espService.robotMode != requiredEspMode ||
        espService.modeChangePending) {
      return 'ESP32 is still switching to ${requiredEspMode.label} — wait a moment.';
    }
    return null;
  }

  void _onLogChanged() {
    if (_disposed) return;
    final log = espService.log;
    final currentTotal = log.totalCount;
    if (currentTotal <= _lastProcessedLogCount) {
      _lastProcessedLogCount = currentTotal;
      return;
    }

    final newCount = currentTotal - _lastProcessedLogCount;
    _lastProcessedLogCount = currentTotal;

    final entries = log.entries;
    final startIdx = (entries.length - newCount).clamp(0, entries.length);
    for (var i = startIdx; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.source == LogSource.esp32 &&
          entry.direction == LogDirection.received) {
        _handleEspReceivedEntry(entry);
      }
    }
  }

  void _handleEspReceivedEntry(CommunicationLogEntry entry) {
    if (!_awaitingEspSortCompletion) return;

    switch (entry.response) {
      case DeviceResponse.sortDone:
        final finishedItem = _activeSortingItem;
        final mode = _activeMode;
        _awaitingEspSortCompletion = false;
        _activeSortingItem = null;
        _updateLatestRecord(outcome: AutoDispatchOutcome.completed);
        _lastNotice = finishedItem != null
            ? 'ESP32 finished sorting ${finishedItem.label} (Bin ${finishedItem.bin}). Ready for next object.'
            : 'ESP32 finished sorting. Ready for next object.';
        _notifySafely();

        if (laptopService.isConnected) {
          unawaited(
            laptopService
                .sendPayload(
                  LaptopProtocol.encodeSortFinished(
                    finishedItem,
                    mode: mode,
                    espStatus: SfraProtocol.responseSortDone,
                  ),
                )
                .catchError((Object _) {}),
          );
        }
      case DeviceResponse.error ||
          DeviceResponse.busy ||
          DeviceResponse.emergencyTimeout:
        _awaitingEspSortCompletion = false;
        _activeSortingItem = null;
        _updateLatestRecord(
          outcome: AutoDispatchOutcome.skipped,
          note: 'ESP32 replied: ${entry.text}',
        );
        _lastNotice = 'Sorting interrupted (${entry.text}).';
        _notifySafely();
      default:
        break;
    }
  }

  void _pushRecord({
    required AutoClassificationMode mode,
    required LaptopClassificationResult result,
    required AutoDispatchOutcome outcome,
    String? note,
  }) {
    _history.insert(
      0,
      AutoClassifiedRecord(
        timestamp: DateTime.now(),
        mode: mode,
        item: result.item,
        coordinate: result.coordinate,
        confidence: result.confidence,
        outcome: outcome,
        note: note,
      ),
    );
    if (_history.length > 50) {
      _history.removeRange(50, _history.length);
    }
  }

  void _updateLatestRecord({
    required AutoDispatchOutcome outcome,
    String? note,
  }) {
    if (_history.isEmpty) return;
    _history[0] = _history.first.copyWith(outcome: outcome, note: note);
  }

  void _notifySafely() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _laptopSub?.cancel();
    espService.removeListener(_onDevicesChanged);
    laptopService.removeListener(_onDevicesChanged);
    espService.log.removeListener(_onLogChanged);
    super.dispose();
  }
}

/// Exposes [AutoSortingCoordinator] to the widget tree.
class AutoSortingScope extends InheritedNotifier<AutoSortingCoordinator> {
  const AutoSortingScope({
    super.key,
    required AutoSortingCoordinator coordinator,
    required super.child,
  }) : super(notifier: coordinator);

  static AutoSortingCoordinator of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<AutoSortingScope>();
    assert(scope != null, 'No AutoSortingScope found in the widget tree.');
    return scope!.notifier!;
  }

  static AutoSortingCoordinator read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<AutoSortingScope>();
    assert(scope != null, 'No AutoSortingScope found in the widget tree.');
    return scope!.notifier!;
  }
}
