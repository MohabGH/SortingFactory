import 'dart:async';

import 'package:flutter/widgets.dart';

import 'connection_status.dart';
import 'robot_command.dart';
import 'robot_communication_service.dart';
import 'sfra_protocol.dart';

/// Keeps the firmware's menu mode in step with the page the user is on.
///
/// The ESP32 only accepts joint angles in ARM_CONTROL and sort letters in
/// MANUAL_SORT, and those modes are reached through `M` → `1`/`2`. When a
/// page needs a mode it sets [target]; the synchronizer then sends the
/// shortest sequence of mode commands (`M`, `1`, `2`, `BACK`, `0`), one at a
/// time, waiting for each `MODE:` reply. Nothing is sent when the robot is
/// already in the right mode, while it is busy or in emergency stop, or when
/// no page requires a mode.
class RobotModeSynchronizer extends ChangeNotifier {
  RobotModeSynchronizer({required this.service, this.maxAttempts = 8}) {
    service.addListener(_onServiceChanged);
    _wasConnected = service.isConnected;
  }

  final RobotCommunicationService service;

  /// Commands sent for one target before giving up (prevents loops when the
  /// firmware keeps refusing).
  final int maxAttempts;

  RobotMode? _target;
  bool _clearWhenReached = false;
  int _attempts = 0;
  bool _sending = false;
  bool _gaveUp = false;
  bool _wasConnected = false;
  bool _disposed = false;

  /// Mode the current page needs, `null` when the current page sends no mode
  /// commands.
  RobotMode? get target => _target;

  /// Synchronisation was abandoned after [maxAttempts]; call [resync].
  bool get gaveUp => _gaveUp;

  /// Whether the robot is connected, idle and in [mode].
  bool isReady(RobotMode mode) =>
      service.isConnected &&
      service.activity == RobotActivity.idle &&
      service.robotMode == mode &&
      !service.modeChangePending;

  set target(RobotMode? mode) {
    if (mode == _target && !_clearWhenReached) return;
    _clearWhenReached = false;
    _target = mode;
    _reset();
    notifyListeners();
    _evaluate();
  }

  /// Returns the firmware to `MODE_STANDBY` (`0`) after leaving Manual Mode,
  /// then clears [target] back to `null` so manual commands from the dock
  /// are not overridden on Home / Automatic Mode.
  void exitToStandby() {
    if (!service.isConnected ||
        service.robotMode == RobotMode.standby ||
        service.robotMode == RobotMode.unknown) {
      if (_target == null && !_clearWhenReached) return;
      _clearWhenReached = false;
      _target = null;
      _reset();
      notifyListeners();
      return;
    }
    _clearWhenReached = true;
    _target = RobotMode.standby;
    _reset();
    notifyListeners();
    _evaluate();
  }

  /// Retries after [gaveUp].
  void resync() {
    _reset();
    notifyListeners();
    _evaluate();
  }

  void _reset() {
    _attempts = 0;
    _gaveUp = false;
  }

  void _onServiceChanged() {
    final connected = service.isConnected;
    if (connected != _wasConnected) {
      _wasConnected = connected;
      if (!connected && _clearWhenReached) {
        _clearWhenReached = false;
        _target = null;
      }
      _reset();
      notifyListeners();
    }
    _evaluate();
  }

  void _evaluate() {
    final target = _target;
    if (_disposed || target == null || _sending || _gaveUp) return;
    if (!service.isConnected ||
        service.modeChangePending ||
        service.activity != RobotActivity.idle) {
      return;
    }

    final current = service.robotMode;
    final command = SfraProtocol.nextModeCommand(current, target);
    if (command == null) {
      _attempts = 0;
      if (_clearWhenReached) {
        _clearWhenReached = false;
        _target = null;
      }
      return;
    }
    if (_attempts >= maxAttempts) {
      _gaveUp = true;
      service.log.error('Could not switch the ESP32 to ${target.label} mode.');
      notifyListeners();
      return;
    }
    if (_attempts == 0) service.log.info('Switching ESP32 to ${target.label}…');
    _attempts++;
    _sending = true;
    // Send outside of the listener callback that triggered the evaluation.
    scheduleMicrotask(() async {
      var sent = false;
      try {
        await service.send(ModeCommand(command));
        sent = true;
      } on CommunicationException {
        // Logged by the service; retried on the next state change or Retry.
      } finally {
        _sending = false;
        // Re-check in case the MODE: reply arrived before send() returned.
        if (sent && !_disposed) _evaluate();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    service.removeListener(_onServiceChanged);
    super.dispose();
  }
}

/// Exposes the [RobotModeSynchronizer] to the widget tree.
class RobotModeScope extends InheritedNotifier<RobotModeSynchronizer> {
  const RobotModeScope({
    super.key,
    required RobotModeSynchronizer synchronizer,
    required super.child,
  }) : super(notifier: synchronizer);

  static RobotModeSynchronizer of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<RobotModeScope>();
    assert(scope != null, 'No RobotModeScope found in the widget tree.');
    return scope!.notifier!;
  }

  static RobotModeSynchronizer read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<RobotModeScope>();
    assert(scope != null, 'No RobotModeScope found in the widget tree.');
    return scope!.notifier!;
  }
}
