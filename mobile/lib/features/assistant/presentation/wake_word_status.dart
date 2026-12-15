import 'package:material_ui/material_ui.dart';

import '../data/voice_platform.dart';
import 'voice_assistant_controller.dart';

/// Shows whether the bundled openWakeWord model is ready on this device.
class WakeWordStatusRow extends StatelessWidget {
  const WakeWordStatusRow({super.key, required this.controller});

  final VoiceAssistantController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = controller.modelStatus;
    final ready = status.isReady;
    final (label, color, icon) = switch (status.status) {
      WakeWordModelStatus.builtIn => (
        'Built in',
        scheme.primary,
        Icons.offline_bolt_rounded,
      ),
      WakeWordModelStatus.unavailable => (
        'Unavailable',
        scheme.error,
        Icons.error_outline_rounded,
      ),
      WakeWordModelStatus.unknown => (
        'Checking…',
        scheme.onSurfaceVariant,
        Icons.hourglass_empty_rounded,
      ),
    };
    final message =
        status.message ??
        (ready
            ? 'Runs fully on-device. No key or download needed.'
            : 'The bundled wake-word model is not available.');

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(icon, color: ready ? scheme.primary : color),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Wake-word model',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  Text(
                    label,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (!ready) ...[
          const SizedBox(width: 8),
          TextButton(
            onPressed: controller.refreshModelStatus,
            child: Text(
              status.status == WakeWordModelStatus.unknown
                  ? 'Refresh'
                  : 'Retry',
            ),
          ),
        ],
      ],
    );
  }
}
