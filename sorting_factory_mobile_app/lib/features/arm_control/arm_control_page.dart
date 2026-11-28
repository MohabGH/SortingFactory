import 'package:flutter/material.dart';

import '../../core/communication/connection_status.dart';
import '../../core/communication/robot_command.dart';
import '../../core/robot/robot_arm_config.dart';
import '../../core/robot/servo_config.dart';
import '../../shared/robot_actions.dart';
import '../../shared/widgets/emergency_stop_bar.dart';
import '../../shared/widgets/page_body.dart';
import '../../shared/widgets/robot_status_banner.dart';
import '../../shared/widgets/section_header.dart';
import 'arm_control_controller.dart';
import 'widgets/servo_angle_field.dart';

/// Robotic Arm Control (firmware sub-mode `1`): one text field per servo to
/// type the target angle, sent as `servo:angle` pairs, plus `H` (HOME).
class ArmControlPage extends StatefulWidget {
  const ArmControlPage({super.key, this.servos = RobotArmConfig.servos});

  final List<ServoConfig> servos;

  @override
  State<ArmControlPage> createState() => _ArmControlPageState();
}

class _ArmControlPageState extends State<ArmControlPage> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final ArmControlController _controller = ArmControlController(
    servos: widget.servos,
  );
  late final Map<int, GlobalKey<FormFieldState<String>>> _fieldKeys = {
    for (final servo in widget.servos)
      servo.id: GlobalKey<FormFieldState<String>>(),
  };

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send(RobotCommand command) =>
      sendRobotCommand(context, command, requiredMode: RobotMode.armControl);

  Future<void> _sendServo(ServoConfig servo) async {
    final isValid = _fieldKeys[servo.id]!.currentState?.validate() ?? false;
    if (!isValid) return;
    await _send(_controller.commandFor(servo));
  }

  Future<void> _sendAll() async {
    final isValid = _formKey.currentState?.validate() ?? false;
    if (!isValid) return;
    await _send(_controller.commandForAll());
  }

  Future<void> _home() async {
    final sent = await sendRobotCommand(
      context,
      const HomeCommand(),
      requiredMode: RobotMode.armControl,
    );
    // The firmware moves every joint to HOME_ANGLES; mirror it in the form.
    if (sent) _reset();
  }

  void _reset() {
    _controller.resetToInitial();
    // Re-validate so any stale error messages are cleared.
    _formKey.currentState?.validate();
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        children: [
          const EmergencyStopBar(),
          Expanded(
            child: PageBody(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  const RobotStatusBanner(
                    requiredMode: RobotMode.armControl,
                    readyMessage:
                        'Type a target angle for each servo, then '
                        'send it individually or all at once.',
                  ),
                  const SectionHeader('Servos'),
                  for (final (index, servo) in widget.servos.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: ServoAngleField(
                        index: index,
                        servo: servo,
                        fieldKey: _fieldKeys[servo.id]!,
                        controller: _controller.fieldFor(servo),
                        validator: (value) =>
                            _controller.validate(servo, value),
                        onSend: () => _sendServo(servo),
                      ),
                    ),
                ],
              ),
            ),
          ),
          _ActionBar(onReset: _reset, onHome: _home, onSendAll: _sendAll),
        ],
      ),
    );
  }
}

class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.onReset,
    required this.onHome,
    required this.onSendAll,
  });

  final VoidCallback onReset;
  final VoidCallback onHome;
  final VoidCallback onSendAll;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: scheme.surfaceContainer,
      child: PageBody(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            children: [
              IconButton.outlined(
                tooltip: 'Reset fields to HOME angles',
                onPressed: onReset,
                icon: const Icon(Icons.restart_alt_rounded),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onHome,
                  icon: const Icon(Icons.home_rounded),
                  label: const Text('Home'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: onSendAll,
                  icon: const Icon(Icons.send_rounded),
                  label: const Text('Send all'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
