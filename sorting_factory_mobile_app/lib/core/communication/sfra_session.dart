import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'communication_log.dart';
import 'connection_status.dart';
import 'sfra_protocol.dart';

/// Transport-independent half of the SFRA protocol.
///
/// Feeds every exchanged message into [log], re-assembles the `\r\n`
/// terminated lines notified by the ESP32 and tracks, from the replies:
///  * the robot's [activity] (ready, moving, sorting, emergency…),
///  * the firmware's menu [mode] (`MODE:…` replies),
///  * whether a mode change is still waiting for its reply.
class SfraSession extends ChangeNotifier {
  SfraSession({
    required this.log,
    this.ackTimeout = const Duration(seconds: 5),
    this.motionTimeout = const Duration(seconds: 90),
    this.lineFlushDelay = const Duration(milliseconds: 150),
  });

  final CommunicationLog log;

  /// How long to wait for the first reply to a command.
  final Duration ackTimeout;

  /// How long a move / sorting cycle may take before giving up. A sorting
  /// cycle has 5 steps at 50 ms per degree, i.e. roughly 15–25 s.
  final Duration motionTimeout;

  /// Text received without a line terminator is shown after this delay.
  final Duration lineFlushDelay;

  RobotActivity _activity = RobotActivity.offline;
  RobotActivity _activityBeforeSend = RobotActivity.offline;
  RobotActivity _activityBeforeEmergency = RobotActivity.idle;
  RobotMode _mode = RobotMode.unknown;
  bool _modeChangePending = false;
  String _buffer = '';
  Timer? _replyTimer;
  Timer? _flushTimer;
  Timer? _emergencyTimer;
  int _emergencySecondsLeft = 0;

  RobotActivity get activity => _activity;

  RobotMode get mode => _mode;

  /// A mode command was sent and its `MODE:` reply has not arrived yet.
  bool get modeChangePending => _modeChangePending;

  /// Seconds remaining in the firmware's 60 s emergency timeout before
  /// auto-returning HOME, or `null` when not in emergency stop.
  int? get emergencySecondsRemaining =>
      _activity == RobotActivity.emergency ? _emergencySecondsLeft : null;

  /// Call once the link is ready. The firmware always resets to STANDBY when
  /// a new BLE connection is established.
  void start() {
    _buffer = '';
    _stopEmergencyCountdown();
    _modeChangePending = false;
    _mode = RobotMode.standby;
    _activity = RobotActivity.idle;
    notifyListeners();
  }

  /// Call when the link is lost or closed.
  void stop() {
    _flushTimer?.cancel();
    _flushPartialLine();
    _replyTimer?.cancel();
    _stopEmergencyCountdown();
    _modeChangePending = false;
    _mode = RobotMode.unknown;
    _activity = RobotActivity.offline;
    notifyListeners();
  }

  /// Records [text] as sent. Call right before the transport writes it.
  void willSend(String text) {
    final kind = SfraProtocol.classify(text);
    switch (kind) {
      case SfraCommandKind.emergencyStop:
        log.sent(text);
        if (_activity == RobotActivity.emergency) {
          log.info(
            'Already stopped: the ESP32 ignores repeated stop '
            'commands.',
          );
          return;
        }
        _beginAwaiting(ackTimeout);
      case SfraCommandKind.clearEmergency:
        log.sent(text);
        if (_activity != RobotActivity.emergency) {
          log.info(
            'The ESP32 ignores CLEAR unless an emergency stop is '
            'active.',
          );
          return;
        }
        // Stay in emergency until EMERGENCY_CLEARED arrives.
        _armReplyTimer(ackTimeout);
      default:
        if (_activity == RobotActivity.emergency) {
          log.info(
            'Emergency stop active: the ESP32 will answer LOCKED '
            'until it is cleared.',
          );
        } else if (_activity.isBusy) {
          log.info(
            'Arm busy: the ESP32 rejects new commands with BUSY '
            'until the current task finishes.',
          );
        }
        log.sent(text);
        if (kind.isModeChange) _modeChangePending = true;
        if (_activity == RobotActivity.emergency) {
          _armReplyTimer(ackTimeout);
        } else {
          _beginAwaiting(ackTimeout);
        }
    }
    notifyListeners();
  }

  /// Call when writing the text passed to [willSend] failed.
  void sendFailed(String reason) {
    log.error('Send failed: $reason');
    _modeChangePending = false;
    if (_activity == RobotActivity.awaitingResponse) {
      if (!_activityBeforeSend.isBusy) _replyTimer?.cancel();
      _activity = _activityBeforeSend;
    }
    notifyListeners();
  }

  /// Feeds raw bytes notified by the microcontroller.
  void addBytes(List<int> bytes) {
    if (bytes.isEmpty) return;
    _buffer += utf8.decode(bytes, allowMalformed: true);
    _drainLines();
    _flushTimer?.cancel();
    if (_buffer.isNotEmpty) {
      _flushTimer = Timer(lineFlushDelay, _flushPartialLine);
    }
  }

  void _drainLines() {
    var cursor = 0;
    final len = _buffer.length;
    while (cursor < len) {
      var breakIdx = -1;
      for (var i = cursor; i < len; i++) {
        final code = _buffer.codeUnitAt(i);
        if (code == 0x0D || code == 0x0A) {
          breakIdx = i;
          break;
        }
      }
      if (breakIdx == -1) break;
      final line = _buffer.substring(cursor, breakIdx);
      cursor = breakIdx + 1;
      if (cursor < len &&
          _buffer.codeUnitAt(breakIdx) == 0x0D &&
          _buffer.codeUnitAt(cursor) == 0x0A) {
        cursor++;
      }
      _handleLine(line);
    }
    if (cursor > 0) {
      _buffer = cursor >= len ? '' : _buffer.substring(cursor);
    }
  }

  void _flushPartialLine() {
    if (_buffer.isEmpty) return;
    final line = _buffer;
    _buffer = '';
    _handleLine(line);
  }

  void _handleLine(String raw) {
    final line = raw.trim();
    if (line.isEmpty) return;
    log.received(line);

    switch (SfraProtocol.parseResponse(line)) {
      case DeviceResponse.moving:
        _startMotion(RobotActivity.moving);
      case DeviceResponse.sorting:
        _startMotion(RobotActivity.sorting);
      case DeviceResponse.sortResumed:
        // TestManualModeP2_3 resumes an interrupted sort directly in MANUAL_SORT.
        _mode = RobotMode.manualSort;
        _modeChangePending = false;
        _startMotion(RobotActivity.sorting);
      case DeviceResponse.done || DeviceResponse.sortDone:
        _replyTimer?.cancel();
        _stopEmergencyCountdown();
        _activity = RobotActivity.idle;
      case DeviceResponse.error:
        _replyTimer?.cancel();
        if (_modeChangePending) {
          // The firmware was not in the mode we believed.
          _modeChangePending = false;
          _mode = RobotMode.unknown;
        }
        _activity = RobotActivity.idle;
      case DeviceResponse.busy:
        _modeChangePending = false;
        _startMotion(
          _activityBeforeSend.isMotion
              ? _activityBeforeSend
              : RobotActivity.moving,
        );
      case DeviceResponse.mode:
        _mode = SfraProtocol.parseMode(line) ?? RobotMode.unknown;
        _modeChangePending = false;
        if (_activity == RobotActivity.awaitingResponse) {
          _replyTimer?.cancel();
          _activity = RobotActivity.idle;
        }
      case DeviceResponse.emergencyStopped:
        _replyTimer?.cancel();
        _modeChangePending = false;
        final before = _activity == RobotActivity.awaitingResponse
            ? _activityBeforeSend
            : _activity;
        _activityBeforeEmergency = before == RobotActivity.emergency
            ? _activityBeforeEmergency
            : before;
        _activity = RobotActivity.emergency;
        _startEmergencyCountdown();
      case DeviceResponse.locked:
        _replyTimer?.cancel();
        _modeChangePending = false;
        if (_activity != RobotActivity.emergency) {
          _activity = RobotActivity.emergency;
          _startEmergencyCountdown();
        }
      case DeviceResponse.emergencyCleared:
        _stopEmergencyCountdown();
        if (_activityBeforeEmergency.isMotion) {
          _startMotion(_activityBeforeEmergency);
        } else {
          // TestManualModeP2_3 returns straight to IDLE without sending DONE.
          _replyTimer?.cancel();
          _activity = RobotActivity.idle;
        }
      case DeviceResponse.emergencyTimeout:
        // The sorting cycle is cancelled; the arm simply returns HOME.
        _stopEmergencyCountdown();
        _startMotion(RobotActivity.moving);
      case DeviceResponse.unknown:
        return;
    }
    notifyListeners();
  }

  void _beginAwaiting(Duration timeout) {
    if (_activity != RobotActivity.awaitingResponse) {
      _activityBeforeSend = _activity;
    }
    _activity = RobotActivity.awaitingResponse;
    _armReplyTimer(timeout);
  }

  void _startMotion(RobotActivity activity) {
    _activity = activity;
    _armReplyTimer(motionTimeout);
  }

  void _armReplyTimer(Duration timeout) {
    _replyTimer?.cancel();
    _replyTimer = Timer(timeout, () {
      log.error('No reply from the ESP32 within ${timeout.inSeconds} s.');
      if (_modeChangePending) {
        _modeChangePending = false;
        _mode = RobotMode.unknown;
      }
      if (_activity.isBusy) _activity = RobotActivity.idle;
      notifyListeners();
    });
  }

  void _startEmergencyCountdown() {
    _emergencyTimer?.cancel();
    _emergencySecondsLeft = SfraProtocol.emergencyTimeout.inSeconds;
    _emergencyTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_activity != RobotActivity.emergency || _disposed) {
        _stopEmergencyCountdown();
        return;
      }
      if (_emergencySecondsLeft > 0) {
        _emergencySecondsLeft--;
        notifyListeners();
      }
    });
  }

  void _stopEmergencyCountdown() {
    _emergencyTimer?.cancel();
    _emergencyTimer = null;
    _emergencySecondsLeft = 0;
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _replyTimer?.cancel();
    _flushTimer?.cancel();
    _emergencyTimer?.cancel();
    super.dispose();
  }
}
