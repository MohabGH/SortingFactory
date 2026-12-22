import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/stream_config.dart';

/// Card displaying the live browser URL (when running), server port/quality/FPS
/// controls, and the Start / Stop server action button.
class BrowserStreamCard extends StatelessWidget {
  const BrowserStreamCard({
    super.key,
    required this.formKey,
    required this.portController,
    required this.quality,
    required this.maxFps,
    required this.gridDivisions,
    required this.sendGridToLaptop,
    required this.serverState,
    required this.browserUrl,
    required this.mjpegStreamUrl,
    required this.activeViewers,
    required this.onQualityChanged,
    required this.onMaxFpsChanged,
    required this.onGridDivisionsChanged,
    required this.onSendGridToLaptopChanged,
    required this.onStartPressed,
    required this.onStopPressed,
  });

  final GlobalKey<FormState> formKey;
  final TextEditingController portController;
  final StreamQualityPreset quality;
  final int maxFps;
  final int gridDivisions;
  final bool sendGridToLaptop;
  final StreamServerState serverState;
  final String? browserUrl;
  final String? mjpegStreamUrl;
  final int activeViewers;
  final ValueChanged<StreamQualityPreset> onQualityChanged;
  final ValueChanged<int> onMaxFpsChanged;
  final ValueChanged<int> onGridDivisionsChanged;
  final ValueChanged<bool> onSendGridToLaptopChanged;
  final VoidCallback onStartPressed;
  final VoidCallback onStopPressed;

  bool get _locked => serverState.isActive;

  Future<void> _copyUrl(BuildContext context, String label, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Copied $label: $url')));
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (serverState == StreamServerState.running &&
                  browserUrl != null) ...[
                _LiveUrlPanel(
                  browserUrl: browserUrl!,
                  mjpegStreamUrl: mjpegStreamUrl,
                  activeViewers: activeViewers,
                  onCopyBrowserUrl: () =>
                      _copyUrl(context, 'browser URL', browserUrl!),
                  onCopyMjpegUrl: mjpegStreamUrl == null
                      ? null
                      : () => _copyUrl(context, 'MJPEG URL', mjpegStreamUrl!),
                ),
                const SizedBox(height: 14),
              ],
              TextFormField(
                key: const ValueKey('stream-port-field'),
                controller: portController,
                enabled: !_locked,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(5),
                ],
                validator: StreamServerConfig.validatePort,
                decoration: const InputDecoration(
                  labelText: 'HTTP port on phone',
                  hintText: '8080',
                  prefixIcon: Icon(Icons.public_rounded),
                ),
              ),
              const SizedBox(height: 12),
              InputDecorator(
                decoration: InputDecoration(
                  labelText: 'Coordinate square grid',
                  prefixIcon: Icon(
                    gridDivisions > 0
                        ? Icons.grid_4x4_rounded
                        : Icons.grid_off_rounded,
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    key: const ValueKey('stream-grid-dropdown'),
                    isExpanded: true,
                    isDense: true,
                    value: gridDivisions,
                    items: [
                      for (final div in StreamServerConfig.supportedGridOptions)
                        DropdownMenuItem(
                          value: div,
                          child: Text(
                            div <= 0
                                ? 'Off (grid disabled)'
                                : '$div×$div squares · red center (0, 0)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (val) {
                      if (val != null) onGridDivisionsChanged(val);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 10),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SwitchListTile(
                  key: const ValueKey('send-grid-to-laptop-switch'),
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  title: const Text(
                    'Send grid to laptop stream',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    gridDivisions <= 0
                        ? 'Grid is disabled'
                        : (sendGridToLaptop
                              ? 'Shown on phone & sent on laptop stream'
                              : 'Phone preview only · clean stream sent to laptop'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: gridDivisions > 0 && sendGridToLaptop,
                  onChanged: gridDivisions > 0
                      ? onSendGridToLaptopChanged
                      : null,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<StreamQualityPreset>(
                      key: const ValueKey('stream-quality-dropdown'),
                      isExpanded: true,
                      initialValue: quality,
                      decoration: const InputDecoration(labelText: 'Quality'),
                      items: [
                        for (final preset in StreamQualityPreset.values)
                          DropdownMenuItem(
                            value: preset,
                            child: Text(
                              preset.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: _locked
                          ? null
                          : (val) {
                              if (val != null) onQualityChanged(val);
                            },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      key: const ValueKey('stream-fps-dropdown'),
                      isExpanded: true,
                      initialValue: maxFps,
                      decoration: const InputDecoration(labelText: 'Max FPS'),
                      items: [
                        for (final fps
                            in StreamServerConfig.supportedFpsOptions)
                          DropdownMenuItem(
                            value: fps,
                            child: Text(
                              '$fps FPS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (val) {
                        if (val != null) onMaxFpsChanged(val);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _ServerActionButton(
                serverState: serverState,
                onStartPressed: onStartPressed,
                onStopPressed: onStopPressed,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveUrlPanel extends StatelessWidget {
  const _LiveUrlPanel({
    required this.browserUrl,
    required this.mjpegStreamUrl,
    required this.activeViewers,
    required this.onCopyBrowserUrl,
    required this.onCopyMjpegUrl,
  });

  final String browserUrl;
  final String? mjpegStreamUrl;
  final int activeViewers;
  final VoidCallback onCopyBrowserUrl;
  final VoidCallback? onCopyMjpegUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final viewerText = activeViewers == 1
        ? '1 browser / AI viewer connected'
        : '$activeViewers browser / AI viewers connected';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.language_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Open this URL in any browser on Wi-Fi',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  browserUrl,
                  key: const ValueKey('live-browser-url'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w800,
                    color: scheme.primary,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('copy-browser-url-button'),
                tooltip: 'Copy browser URL',
                onPressed: onCopyBrowserUrl,
                icon: const Icon(Icons.copy_rounded),
              ),
            ],
          ),
          if (mjpegStreamUrl != null) ...[
            const Divider(height: 12),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    'AI MJPEG: $mjpegStreamUrl',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy MJPEG stream URL',
                  visualDensity: VisualDensity.compact,
                  onPressed: onCopyMjpegUrl,
                  icon: const Icon(Icons.content_copy_rounded, size: 18),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          Text(
            viewerText,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ServerActionButton extends StatelessWidget {
  const _ServerActionButton({
    required this.serverState,
    required this.onStartPressed,
    required this.onStopPressed,
  });

  final StreamServerState serverState;
  final VoidCallback onStartPressed;
  final VoidCallback onStopPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return switch (serverState) {
      StreamServerState.starting => const FilledButton.tonal(
        onPressed: null,
        child: Text('Starting stream server…'),
      ),
      StreamServerState.running => FilledButton.icon(
        key: const ValueKey('stop-stream-button'),
        style: FilledButton.styleFrom(
          backgroundColor: scheme.error,
          foregroundColor: scheme.onError,
        ),
        onPressed: onStopPressed,
        icon: const Icon(Icons.stop_circle_outlined),
        label: const Text(
          'Stop browser stream',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      StreamServerState.stopped || StreamServerState.error => FilledButton.icon(
        key: const ValueKey('start-stream-button'),
        onPressed: onStartPressed,
        icon: const Icon(Icons.wifi_tethering_rounded),
        label: const Text(
          'Start browser stream URL',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    };
  }
}
