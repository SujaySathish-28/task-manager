import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/utils/wake_word_profiles.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/assistant_orb.dart';
import '../../../core/widgets/microphone_permission_tile.dart';
import '../../../core/widgets/section_card.dart';
import '../../onboarding/presentation/assistant_profile_controller.dart';

class AssistantScreen extends StatelessWidget {
  const AssistantScreen({super.key, this.onOpenSettings});

  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = context.watch<AssistantProfileController>().profile;
    final displayName = profile?.displayName ?? 'Magnus';
    final wakeWord = wakeWordLabel(profile?.wakeWordProfile ?? 'magnus');
    final voiceEnabled = profile?.voiceEnabled ?? true;
    final repliesEnabled = profile?.voiceRepliesEnabled ?? true;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 20,
        title: Text('Assistant', style: theme.textTheme.titleLarge),
        actions: [
          IconButton(
            tooltip: 'Assistant settings',
            onPressed: onOpenSettings,
            icon: const Icon(Icons.tune_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: AppBackdrop(
        child: SafeArea(
          top: false,
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 110),
            children: [
              Center(
                child: Column(
                  children: [
                    const AssistantOrb(size: 132),
                    const SizedBox(height: 22),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.mic_off_rounded,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'NOT LISTENING YET',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      displayName,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.8,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Wake word: “Hey $wakeWord”',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Text(
                        'Your assistant identity is ready. Wake-word listening, '
                        'speech capture, and voice actions arrive in the voice '
                        'phase — this build never listens in the background.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          height: 1.5,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Profile', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 14),
                    _InfoRow(
                      icon: Icons.badge_outlined,
                      label: 'Display name',
                      value: displayName,
                    ),
                    const SizedBox(height: 12),
                    _InfoRow(
                      icon: Icons.graphic_eq_rounded,
                      label: 'Wake-word profile',
                      value: 'Hey $wakeWord',
                    ),
                    const SizedBox(height: 12),
                    _InfoRow(
                      icon: Icons.record_voice_over_outlined,
                      label: 'Voice input',
                      value: voiceEnabled ? 'Enabled' : 'Disabled',
                    ),
                    const SizedBox(height: 12),
                    _InfoRow(
                      icon: Icons.volume_up_outlined,
                      label: 'Spoken replies',
                      value: repliesEnabled ? 'Enabled' : 'Disabled',
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: onOpenSettings,
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Personalize assistant'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Coming in the voice phase',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    _PlannedFeature(
                      icon: Icons.hearing_rounded,
                      title: 'Wake-word detection',
                      message: 'Say “Hey $wakeWord” to summon the assistant.',
                    ),
                    const _PlannedFeature(
                      icon: Icons.mic_rounded,
                      title: 'Push-to-talk',
                      message: 'Capture a command when you choose to speak.',
                    ),
                    const _PlannedFeature(
                      icon: Icons.playlist_add_check_rounded,
                      title: 'Voice task capture',
                      message: 'Create and reschedule tasks hands-free.',
                    ),
                    const _PlannedFeature(
                      icon: Icons.wb_sunny_outlined,
                      title: 'Spoken daily brief',
                      message: 'Hear your priorities and due dates each day.',
                      isLast: true,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const MicrophonePermissionTile(
                description:
                    'Optional today. Required before background wake-word '
                    'listening can be enabled in the voice phase.',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 20, color: scheme.onSurfaceVariant),
        const SizedBox(width: 12),
        Expanded(
          child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
        ),
        Text(
          value,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}

class _PlannedFeature extends StatelessWidget {
  const _PlannedFeature({
    required this.icon,
    required this.title,
    required this.message,
    this.isLast = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: scheme.primary),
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
                        title,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        'Planned',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
