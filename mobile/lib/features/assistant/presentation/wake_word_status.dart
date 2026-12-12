import 'package:material_ui/material_ui.dart';

import '../data/voice_platform.dart';
import 'voice_assistant_controller.dart';

/// Shows the on-device wake-word model status with a one-time prepare action.
class WakeWordStatusRow extends StatelessWidget {
  const WakeWordStatusRow({super.key, required this.controller});

  final VoiceAssistantController controller;

  Future<void> _prepare(BuildContext context) async {
    final prepared = await controller.provisionWakeWord();
    if (!context.mounted || prepared) return;
    final message = controller.error;
    if (message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = controller.modelStatus;
    final ready = status.isReady;
    final (label, color) = switch (status.status) {
      WakeWordModelStatus.builtIn => ('Built in', scheme.primary),
      WakeWordModelStatus.ready => ('Ready', scheme.primary),
      WakeWordModelStatus.needsProvisioning => (
        'One-time setup',
        scheme.tertiary,
      ),
      WakeWordModelStatus.failed => ('Needs attention', scheme.error),
      WakeWordModelStatus.unknown => ('Checking…', scheme.onSurfaceVariant),
    };

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(
          ready ? Icons.offline_bolt_rounded : Icons.cloud_download_outlined,
          color: ready ? scheme.primary : scheme.onSurfaceVariant,
        ),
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
                status.message ??
                    (ready
                        ? 'Detection stays offline after preparation.'
                        : 'Prepare this profile once before using it.'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        if (controller.provisioning)
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          )
        else if (!ready)
          TextButton(
            onPressed: status.status == WakeWordModelStatus.unknown
                ? controller.refreshModelStatus
                : controller.hasAccessKey
                ? () => _prepare(context)
                : null,
            child: Text(
              status.status == WakeWordModelStatus.unknown ? 'Refresh' : 'Prepare',
            ),
          ),
      ],
    );
  }
}
