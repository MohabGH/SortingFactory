import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/communication/connection_status.dart';
import '../../../core/laptop/auto_sorting_coordinator.dart';
import '../../../core/laptop/laptop_communication_service.dart';
import '../../../core/laptop/laptop_protocol.dart';
import '../../../core/laptop/laptop_scope.dart';

/// Card on the Monitoring Phone for connecting to the always-waiting AI Laptop
/// over Wi-Fi (`ws://<laptop-ip>:<port><path>`).
class LaptopConnectionCard extends StatefulWidget {
  const LaptopConnectionCard({super.key});

  @override
  State<LaptopConnectionCard> createState() => _LaptopConnectionCardState();
}

class _LaptopConnectionCardState extends State<LaptopConnectionCard> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _hostController = TextEditingController();
  late final TextEditingController _portController = TextEditingController(
    text: '${LaptopProtocol.defaultPort}',
  );
  late final TextEditingController _pathController = TextEditingController(
    text: LaptopProtocol.defaultPath,
  );
  bool _syncedInitial = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_syncedInitial) return;
    _syncedInitial = true;
    final laptop = LaptopScope.of(context);
    if (laptop.host.isNotEmpty) {
      _hostController.text = laptop.host;
    }
    _portController.text = '${laptop.port}';
    _pathController.text = laptop.path;
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  void _connect() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    final laptop = LaptopScope.read(context);
    final port =
        int.tryParse(_portController.text.trim()) ?? LaptopProtocol.defaultPort;
    unawaited(
      laptop.connect(
        host: _hostController.text.trim(),
        port: port,
        path: _pathController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final laptop = LaptopScope.of(context);
    final status = laptop.status;
    final locked = status == ConnectionStatus.connecting || status == ConnectionStatus.connected;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    laptop.isConnected
                        ? Icons.laptop_mac_rounded
                        : Icons.phonelink_off_rounded,
                    color: laptop.isConnected ? scheme.primary : scheme.outline,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'AI Laptop Wi-Fi Link',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          laptop.isConnected
                              ? '${laptop.remoteState.label} · ${laptop.endpointLabel}'
                              : (laptop.statusMessage ??
                                    'Disconnected · Laptop waits for mode selection'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusBadge(status: status),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      key: const ValueKey('laptop-host-field'),
                      controller: _hostController,
                      enabled: !locked,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      validator: WebSocketLaptopCommunicationService.validateHost,
                      decoration: const InputDecoration(
                        labelText: 'Laptop IP / Host',
                        hintText: '192.168.1.2',
                        prefixIcon: Icon(Icons.wifi_rounded),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      key: const ValueKey('laptop-port-field'),
                      controller: _portController,
                      enabled: !locked,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(5),
                      ],
                      validator: WebSocketLaptopCommunicationService.validatePort,
                      decoration: const InputDecoration(
                        labelText: 'Port',
                        hintText: '8765',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextFormField(
                key: const ValueKey('laptop-path-field'),
                controller: _pathController,
                enabled: !locked,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'WebSocket path',
                  hintText: '/ws',
                  prefixIcon: Icon(Icons.route_rounded),
                ),
              ),
              const SizedBox(height: 14),
              switch (status) {
                ConnectionStatus.connected => OutlinedButton.icon(
                  key: const ValueKey('laptop-disconnect-button'),
                  onPressed: laptop.disconnect,
                  icon: const Icon(Icons.link_off_rounded),
                  label: const Text(
                    'Disconnect from laptop',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ConnectionStatus.connecting => const FilledButton.tonal(
                  onPressed: null,
                  child: Text('Connecting to laptop…'),
                ),
                _ => FilledButton.icon(
                  key: const ValueKey('laptop-connect-button'),
                  onPressed: _connect,
                  icon: const Icon(Icons.cast_connected_rounded),
                  label: const Text(
                    'Connect to laptop',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              },
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final ConnectionStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = switch (status) {
      ConnectionStatus.connected => scheme.primary,
      ConnectionStatus.connecting => scheme.tertiary,
      _ => scheme.error,
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        status.label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Expandable protocol reference documenting the exact WebSocket JSON signals
/// exchanged between the Monitoring Phone, Laptop AI, and ESP32.
class LaptopProtocolGuideCard extends StatelessWidget {
  const LaptopProtocolGuideCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mono = theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace');
    final profile = AutoSortingScope.of(context).espProfile;
    final isAutoXy =
        profile == AutoEspDispatchProfile.nativeAutoWithCoordinates;

    Widget row(String title, String body) => ListTile(
      dense: true,
      title: Text(title),
      subtitle: SelectableText(body, style: mono),
    );

    return Card(
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: const Icon(Icons.schema_outlined),
        title: const Text('Laptop ↔ Phone ↔ ESP32 signal protocol'),
        subtitle: const Text('JSON message contract for Automatic Mode'),
        children: [
          row(
            '1. Phone → ESP32 & Laptop (mode selected)',
            '${isAutoXy ? '• To ESP32 (Bluetooth): A  →  ESP32 replies MODE:AUTO' : '• To ESP32 (Bluetooth): M → 2  →  ESP32 replies MODE:MANUAL_SORT'}\n'
                '• To Laptop (Wi-Fi): {"type":"select_mode","mode":"shape" | "color" | "material"}',
          ),
          row(
            '2. Laptop → Phone (classification + grid coordinate)',
            '{"type":"classification","code":"R","item":"red","x":1,"y":-1,"confidence":0.95}\n'
                '(Coordinates are relative to the red middle square (0, 0).)',
          ),
          row(
            '3. Phone → ESP32 & Laptop (sorting started)',
            '${isAutoXy ? '• To ESP32 (Bluetooth): <Letter>,<X>,<Y>  (e.g. R,1,-1 | T,0,2 | Z,-1,0)' : '• To ESP32 (Bluetooth): R / B / G | S / T / C | P / L / Z'}\n'
                '• To Laptop (Wi-Fi): {"type":"sort_started","mode":"color","code":"R","item":"red","bin":1,"coordinate":{"x":1,"y":-1}}',
          ),
          row(
            '4. ESP32 → Phone → Laptop (sorting finished)',
            '• From ESP32: SORT_DONE\n'
                '• To Laptop: {"type":"sort_finished","status":"SORT_DONE","mode":"color","code":"R","item":"red","bin":1}',
          ),
          row(
            '5. Phone → ESP32 & Laptop (mode exited)',
            '• To ESP32 (Bluetooth): 0  →  ESP32 replies MODE:STANDBY\n'
                '• To Laptop (Wi-Fi): {"type":"stop_mode","state":"waiting"}',
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
