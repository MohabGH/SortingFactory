import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/communication/communication_log.dart';
import '../../core/communication/communication_scope.dart';
import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_command.dart';
import '../../core/communication/robot_communication_service.dart';
import '../../core/communication/sfra_protocol.dart';
import '../../core/laptop/laptop_scope.dart';
import '../../core/navigation/app_page_id.dart';
import '../../core/navigation/navigation_scope.dart';

/// Drop-up command window docked at the bottom of every page.
///
/// Collapsed it is a slim bar showing the robot's activity, the latest
/// message, an unread counter and an emergency STOP / RESUME button. Tap or
/// drag it up to reveal the full traffic log and a raw command input; drag
/// the bar to resize, drag it down (or press back) to collapse.
class CommandDock extends StatefulWidget {
  const CommandDock({
    super.key,
    required this.expanded,
    required this.maxHeight,
  });

  /// Expanded state, owned by the shell so the back button can collapse it.
  final ValueNotifier<bool> expanded;

  /// Maximum total height of the dock when expanded.
  final double maxHeight;

  @override
  State<CommandDock> createState() => _CommandDockState();
}

class _CommandDockState extends State<CommandDock> {
  static const double _barHeight = 56;
  static const double _inputHeight = 64;
  static const double _minLogHeight = 72;

  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  double _preferredLogHeight = 220;
  int _seenTotal = 0;
  bool _sending = false;
  bool _dragging = false;
  LogSource _targetPeer = LogSource.esp32;

  bool get _expanded => widget.expanded.value;

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  double get _maxLogHeight =>
      (widget.maxHeight - _barHeight - _inputHeight).clamp(0, double.infinity);

  void _toggle() => widget.expanded.value = !_expanded;

  void _onDragStart(DragStartDetails _) {
    if (!_dragging) setState(() => _dragging = true);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final dy = details.primaryDelta ?? 0;
    if (!_expanded) {
      if (dy < -4) widget.expanded.value = true;
      return;
    }
    setState(() {
      _preferredLogHeight = (_preferredLogHeight - dy).clamp(
        _minLogHeight,
        _maxLogHeight.clamp(_minLogHeight, 2000),
      );
    });
  }

  void _onDragEnd(DragEndDetails details) {
    if (_dragging) setState(() => _dragging = false);
    if (_expanded && (details.primaryVelocity ?? 0) > 600) {
      widget.expanded.value = false;
    }
  }

  void _onDragCancel() {
    if (_dragging) setState(() => _dragging = false);
  }

  Future<void> _submit() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;

    if (_targetPeer == LogSource.laptop) {
      await _submitToLaptop(text);
    } else {
      await _submitToEsp(text);
    }
  }

  Future<void> _submitToEsp(String text) async {
    final service = CommunicationScope.read(context);
    if (!service.isConnected) return;

    setState(() => _sending = true);
    try {
      await service.send(RawTextCommand(text));
      _input.clear();
    } on CommunicationException {
      // Already recorded in the log shown right above the input.
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    if (mounted) _focus.requestFocus();
  }

  Future<void> _submitToLaptop(String text) async {
    final laptop = LaptopScope.maybeRead(context);
    if (laptop == null || !laptop.isConnected) return;

    setState(() => _sending = true);
    try {
      await laptop.sendPayload(text);
      _input.clear();
    } on CommunicationException {
      // Already recorded in the log shown right above the input.
    } finally {
      if (mounted) setState(() => _sending = false);
    }
    if (mounted) _focus.requestFocus();
  }

  Future<void> _sendEmergency(RobotCommand command) async {
    final service = CommunicationScope.read(context);
    if (!service.isConnected) {
      final navigation = NavigationScope.read(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text(
              'Not connected to ${SfraProtocol.deviceName}. Connect first to '
              'use Emergency Stop.',
            ),
            action: SnackBarAction(
              label: 'Settings',
              onPressed: () => navigation.goTo(AppPageId.settings),
            ),
          ),
        );
      return;
    }
    try {
      await service.send(command);
    } on CommunicationException {
      // Logged by the service.
    }
  }

  Future<void> _copyLog(CommunicationLog log) async {
    final text = log.entries.map(_ConsoleLine.plainText).join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Log copied')));
  }

  @override
  Widget build(BuildContext context) {
    final service = CommunicationScope.of(context);
    final laptop = LaptopScope.maybeOf(context);
    final scheme = Theme.of(context).colorScheme;
    final targetConnected = _targetPeer == LogSource.laptop
        ? (laptop?.isConnected ?? false)
        : service.isConnected;

    return ValueListenableBuilder<bool>(
      valueListenable: widget.expanded,
      builder: (context, expanded, _) {
        final logHeight = _preferredLogHeight.clamp(0.0, _maxLogHeight);
        final inEmergency = service.activity == RobotActivity.emergency;
        return Material(
          color: inEmergency
              ? scheme.errorContainer
              : scheme.surfaceContainerLow,
          elevation: 8,
          shadowColor: scheme.shadow,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListenableBuilder(
                  listenable: service.log,
                  builder: (context, _) {
                    final log = service.log;
                    // Everything is "read" while the window is open.
                    if (expanded) _seenTotal = log.totalCount;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragStart: _onDragStart,
                      onVerticalDragUpdate: _onDragUpdate,
                      onVerticalDragEnd: _onDragEnd,
                      onVerticalDragCancel: _onDragCancel,
                      child: _DockBar(
                        height: _barHeight,
                        expanded: expanded,
                        service: service,
                        lastEntry: log.isEmpty ? null : log.entries.last,
                        unread: expanded ? 0 : log.totalCount - _seenTotal,
                        onToggle: _toggle,
                        onStop: () =>
                            _sendEmergency(const EmergencyStopCommand()),
                        onResume: () =>
                            _sendEmergency(const ClearEmergencyCommand()),
                        onCopy: log.isEmpty ? null : () => _copyLog(log),
                        onClear: log.isEmpty ? null : log.clear,
                      ),
                    );
                  },
                ),
                AnimatedSize(
                  duration: _dragging
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: expanded
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (logHeight >= 40)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: SizedBox(
                                  height: logHeight,
                                  child: _ConsoleLog(log: service.log),
                                ),
                              ),
                            _ConsoleInput(
                              controller: _input,
                              focusNode: _focus,
                              targetPeer: _targetPeer,
                              hasLaptopOption: laptop != null,
                              connected: targetConnected,
                              sending: _sending,
                              onToggleTarget: () => setState(() {
                                _targetPeer = _targetPeer == LogSource.esp32
                                    ? LogSource.laptop
                                    : LogSource.esp32;
                              }),
                              onSubmit: _submit,
                            ),
                          ],
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _MenuAction { copy, clear }

class _DockBar extends StatelessWidget {
  const _DockBar({
    required this.height,
    required this.expanded,
    required this.service,
    required this.lastEntry,
    required this.unread,
    required this.onToggle,
    required this.onStop,
    required this.onResume,
    required this.onCopy,
    required this.onClear,
  });

  final double height;
  final bool expanded;
  final RobotCommunicationService service;
  final CommunicationLogEntry? lastEntry;
  final int unread;
  final VoidCallback onToggle;
  final VoidCallback onStop;
  final VoidCallback onResume;
  final VoidCallback? onCopy;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activity = service.activity;

    return InkWell(
      onTap: onToggle,
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            const SizedBox(height: 4),
            Container(
              width: 32,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
                child: Row(
                  children: [
                    Badge(
                      isLabelVisible: unread > 0,
                      label: Text(unread > 99 ? '99+' : '$unread'),
                      child: Icon(
                        Icons.terminal_rounded,
                        size: 20,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            'Command window',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (!expanded && lastEntry != null)
                            Text(
                              _ConsoleLine.plainText(lastEntry!),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _ConsoleLine.mono(theme).copyWith(
                                color: scheme.onSurfaceVariant,
                                fontSize: 11,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    _ActivityPill(
                      activity: activity,
                      emergencySecondsRemaining:
                          service.emergencySecondsRemaining,
                    ),
                    const SizedBox(width: 6),
                    if (activity == RobotActivity.emergency)
                      _DockActionButton(
                        label: 'RESUME',
                        tooltip: 'Clear emergency and resume',
                        icon: Icons.play_arrow_rounded,
                        background: scheme.error,
                        foreground: scheme.onError,
                        onPressed: onResume,
                      )
                    else
                      _DockActionButton(
                        label: 'STOP',
                        tooltip: 'Emergency stop',
                        icon: Icons.front_hand_rounded,
                        background: service.isConnected
                            ? scheme.error
                            : scheme.errorContainer.withValues(alpha: 0.7),
                        foreground: service.isConnected
                            ? scheme.onError
                            : scheme.onErrorContainer,
                        onPressed: onStop,
                      ),
                    if (expanded)
                      PopupMenuButton<_MenuAction>(
                        tooltip: 'Log options',
                        icon: const Icon(Icons.more_vert_rounded),
                        onSelected: (action) => switch (action) {
                          _MenuAction.copy => onCopy?.call(),
                          _MenuAction.clear => onClear?.call(),
                        },
                        itemBuilder: (context) => [
                          PopupMenuItem(
                            value: _MenuAction.copy,
                            enabled: onCopy != null,
                            child: const ListTile(
                              leading: Icon(Icons.copy_all_rounded),
                              title: Text('Copy log'),
                            ),
                          ),
                          PopupMenuItem(
                            value: _MenuAction.clear,
                            enabled: onClear != null,
                            child: const ListTile(
                              leading: Icon(Icons.delete_sweep_outlined),
                              title: Text('Clear log'),
                            ),
                          ),
                        ],
                      ),
                    IconButton(
                      tooltip: expanded
                          ? 'Hide command window'
                          : 'Show command window',
                      visualDensity: VisualDensity.compact,
                      onPressed: onToggle,
                      icon: Icon(
                        expanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_up_rounded,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DockActionButton extends StatelessWidget {
  const _DockActionButton({
    required this.label,
    required this.tooltip,
    required this.icon,
    required this.background,
    required this.foreground,
    required this.onPressed,
  });

  final String label;
  final String tooltip;
  final IconData icon;
  final Color background;
  final Color foreground;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: background,
          foregroundColor: foreground,
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          visualDensity: VisualDensity.compact,
          textStyle: const TextStyle(
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label),
      ),
    );
  }
}

class _ActivityPill extends StatelessWidget {
  const _ActivityPill({required this.activity, this.emergencySecondsRemaining});

  final RobotActivity activity;
  final int? emergencySecondsRemaining;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = switch (activity) {
      RobotActivity.offline => scheme.outline,
      RobotActivity.idle => scheme.primary,
      RobotActivity.emergency => scheme.error,
      RobotActivity.awaitingResponse ||
      RobotActivity.moving ||
      RobotActivity.sorting => scheme.tertiary,
    };

    final label = switch (activity) {
      RobotActivity.emergency =>
        emergencySecondsRemaining == null
            ? 'E-STOP'
            : 'E-STOP ${emergencySecondsRemaining}s',
      _ => activity.label,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (activity.isBusy)
            RepaintBoundary(
              child: SizedBox.square(
                dimension: 10,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: color,
                ),
              ),
            )
          else
            Icon(Icons.circle, size: 8, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConsoleLog extends StatelessWidget {
  const _ConsoleLog({required this.log});

  final CommunicationLog log;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ListenableBuilder(
          listenable: log,
          builder: (context, _) {
            final entries = log.entries;
            if (entries.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    'Messages sent & received with ESP32 and Laptop appear here.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              );
            }
            // Reversed so the newest line stays pinned to the bottom without
            // expensive SelectionArea geometry registration on 500 live items.
            return ListView.builder(
              reverse: true,
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: entries.length,
              itemBuilder: (context, index) =>
                  _ConsoleLine(entry: entries[entries.length - 1 - index]),
            );
          },
        ),
      ),
    );
  }
}

class _ConsoleLine extends StatelessWidget {
  const _ConsoleLine({required this.entry});

  final CommunicationLogEntry entry;

  static TextStyle mono(ThemeData theme) =>
      (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['Menlo', 'Consolas', 'Courier New'],
        height: 1.35,
      );

  static String _tag(LogDirection direction) => switch (direction) {
    LogDirection.sent => 'TX',
    LogDirection.received => 'RX',
    LogDirection.info => '--',
    LogDirection.error => '!!',
  };

  static String _time(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  static String plainText(CommunicationLogEntry e) =>
      '${_time(e.time)} [${e.source.tag}] ${_tag(e.direction)} ${e.text}';

  Color _color(ColorScheme scheme, Brightness brightness) {
    final success = brightness == Brightness.dark
        ? const Color(0xFF81C784)
        : const Color(0xFF2E7D32);
    if (entry.source == LogSource.laptop) {
      return switch (entry.direction) {
        LogDirection.sent => scheme.tertiary,
        LogDirection.received => success,
        LogDirection.info => scheme.onSurfaceVariant,
        LogDirection.error => scheme.error,
      };
    }
    return switch (entry.direction) {
      LogDirection.sent => scheme.primary,
      LogDirection.info => scheme.onSurfaceVariant,
      LogDirection.error => scheme.error,
      LogDirection.received => switch (entry.response) {
        DeviceResponse.done || DeviceResponse.sortDone => success,
        DeviceResponse.error ||
        DeviceResponse.busy ||
        DeviceResponse.locked ||
        DeviceResponse.emergencyStopped ||
        DeviceResponse.emergencyTimeout => scheme.error,
        DeviceResponse.moving ||
        DeviceResponse.sorting ||
        DeviceResponse.sortResumed ||
        DeviceResponse.emergencyCleared => scheme.tertiary,
        _ => scheme.secondary,
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = _color(scheme, theme.brightness);
    final peerColor = entry.source == LogSource.laptop
        ? scheme.tertiary
        : scheme.primary;
    final isMessage =
        entry.direction == LogDirection.sent ||
        entry.direction == LogDirection.received;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Text.rich(
        TextSpan(
          style: mono(theme),
          children: [
            TextSpan(
              text: '${_time(entry.time)} ',
              style: TextStyle(color: scheme.outline),
            ),
            TextSpan(
              text: '[${entry.source.tag}] ',
              style: TextStyle(
                color: peerColor,
                fontWeight: FontWeight.w700,
              ),
            ),
            TextSpan(
              text: '${_tag(entry.direction)} ',
              style: TextStyle(color: color, fontWeight: FontWeight.w700),
            ),
            TextSpan(
              text: entry.text,
              style: TextStyle(
                color: isMessage ? color : scheme.onSurfaceVariant,
                fontWeight: isMessage ? FontWeight.w600 : FontWeight.w400,
                fontStyle: isMessage ? FontStyle.normal : FontStyle.italic,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConsoleInput extends StatelessWidget {
  const _ConsoleInput({
    required this.controller,
    required this.focusNode,
    required this.targetPeer,
    required this.hasLaptopOption,
    required this.connected,
    required this.sending,
    required this.onToggleTarget,
    required this.onSubmit,
  });

  static final TextInputFormatter _printableAsciiFormatter =
      FilteringTextInputFormatter.allow(RegExp(r'[ -~]'));
  static final TextInputFormatter _lengthFormatter =
      LengthLimitingTextInputFormatter(300);

  final TextEditingController controller;
  final FocusNode focusNode;
  final LogSource targetPeer;
  final bool hasLaptopOption;
  final bool connected;
  final bool sending;
  final VoidCallback onToggleTarget;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLaptop = targetPeer == LogSource.laptop;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) {
          final text = value.text.trim();
          final info = (!isLaptop && text.isNotEmpty)
              ? SfraProtocol.describe(text)
              : null;
          final canSend = connected && !sending && text.isNotEmpty;

          return Row(
            children: [
              if (hasLaptopOption) ...[
                _PeerTargetButton(
                  targetPeer: targetPeer,
                  onTap: onToggleTarget,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: TextField(
                  key: const ValueKey('console-input'),
                  controller: controller,
                  focusNode: focusNode,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSubmit(),
                  inputFormatters: [
                    // Printable ASCII covers both ESP32 commands and Laptop JSON.
                    _printableAsciiFormatter,
                    _lengthFormatter,
                  ],
                  style: _ConsoleLine.mono(
                    Theme.of(context),
                  ).copyWith(fontSize: 14),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: _hintText(isLaptop: isLaptop, connected: connected),
                    prefixIcon: hasLaptopOption
                        ? null
                        : const Icon(Icons.chevron_right_rounded),
                    suffixIcon: info == null
                        ? null
                        : Tooltip(
                            message: info.text,
                            triggerMode: TooltipTriggerMode.tap,
                            child: Icon(
                              info.valid
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.warning_amber_rounded,
                              color: info.valid ? scheme.primary : scheme.error,
                            ),
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                tooltip: connected ? 'Send command' : 'Not connected',
                onPressed: canSend ? onSubmit : null,
                icon: sending
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send_rounded),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _hintText({required bool isLaptop, required bool connected}) {
    if (!connected) {
      return isLaptop
          ? 'Connect to laptop to send'
          : 'Connect to ESP32 to send';
    }
    return isLaptop
        ? 'e.g. {"type":"select_mode","mode":"color"}'
        : 'e.g. M, 1, ${SfraProtocol.example}, R, H, E';
  }
}

class _PeerTargetButton extends StatelessWidget {
  const _PeerTargetButton({required this.targetPeer, required this.onTap});

  final LogSource targetPeer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isLaptop = targetPeer == LogSource.laptop;
    final bg = isLaptop ? scheme.tertiaryContainer : scheme.primaryContainer;
    final fg = isLaptop ? scheme.onTertiaryContainer : scheme.onPrimaryContainer;

    return Tooltip(
      message: 'Tap to switch send target (ESP32 / Laptop)',
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: const ValueKey('console-target-toggle'),
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isLaptop ? Icons.laptop_mac_rounded : Icons.memory_rounded,
                  size: 16,
                  color: fg,
                ),
                const SizedBox(width: 4),
                Text(
                  targetPeer.tag,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
