import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/models/assistant_profile.dart';
import '../../../core/utils/wake_word_profiles.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/assistant_orb.dart';
import '../../../core/widgets/error_banner.dart';
import '../../../core/widgets/microphone_permission_tile.dart';
import '../../../core/widgets/section_card.dart';
import 'assistant_profile_controller.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, required this.profile});

  final AssistantProfile profile;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const int _pageCount = 3;

  late final TextEditingController _nameController;
  late final PageController _pageController;
  late String _wakeWordProfile;
  late bool _voiceEnabled;
  late bool _voiceRepliesEnabled;
  late NotificationPreferences _notificationPreferences;
  int _page = 0;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    _nameController = TextEditingController(text: profile.displayName);
    _pageController = PageController();
    _wakeWordProfile = profile.wakeWordProfile;
    _voiceEnabled = profile.voiceEnabled;
    _voiceRepliesEnabled = profile.voiceRepliesEnabled;
    _notificationPreferences = profile.notificationPreferences;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _next() {
    FocusScope.of(context).unfocus();
    if (_page == 0) {
      final name = _nameController.text.trim();
      if (name.length < 2) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Give your assistant a name with at least 2 characters.',
            ),
          ),
        );
        return;
      }
    }
    if (_page >= _pageCount - 1) {
      _finish();
      return;
    }
    _pageController.nextPage(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _back() {
    if (_page == 0) return;
    _pageController.previousPage(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _finish() async {
    if (_finishing) return;
    final name = _nameController.text.trim();
    if (name.length < 2 || name.length > 40) {
      _pageController.animateToPage(
        1,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Assistant name must be between 2 and 40 characters.'),
        ),
      );
      return;
    }
    setState(() => _finishing = true);
    final saved = await context.read<AssistantProfileController>().update({
      'displayName': name,
      'wakeWordProfile': _wakeWordProfile,
      'voiceEnabled': _voiceEnabled,
      'voiceRepliesEnabled': _voiceRepliesEnabled,
      'notificationPreferences': _notificationPreferences.toJson(),
      'onboardingCompleted': true,
    });
    if (!mounted) return;
    setState(() => _finishing = false);
    if (!saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save your setup. Please try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AssistantProfileController>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isLast = _page == _pageCount - 1;
    return Scaffold(
      body: AppBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: Row(
                  children: [
                    Text(
                      'Set up your assistant',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${_page + 1} of $_pageCount',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: (_page + 1) / _pageCount,
                    minHeight: 6,
                    backgroundColor: scheme.surfaceContainerHighest,
                  ),
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (page) => setState(() => _page = page),
                  children: [
                    const _WelcomeStep(),
                    _IdentityStep(
                      nameController: _nameController,
                      wakeWordProfile: _wakeWordProfile,
                      onWakeWordChanged: (value) =>
                          setState(() => _wakeWordProfile = value),
                    ),
                    _PreferencesStep(
                      voiceEnabled: _voiceEnabled,
                      voiceRepliesEnabled: _voiceRepliesEnabled,
                      onVoiceEnabledChanged: (value) =>
                          setState(() => _voiceEnabled = value),
                      onVoiceRepliesChanged: (value) =>
                          setState(() => _voiceRepliesEnabled = value),
                      preferences: _notificationPreferences,
                      onPreferencesChanged: (value) =>
                          setState(() => _notificationPreferences = value),
                    ),
                  ],
                ),
              ),
              if (controller.error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                  child: ErrorBanner(message: controller.error!),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
                child: Row(
                  children: [
                    if (_page > 0)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _finishing ? null : _back,
                          child: const Text('Back'),
                        ),
                      ),
                    if (_page > 0) const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        onPressed: _finishing ? null : _next,
                        child: _finishing
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.4,
                                ),
                              )
                            : Text(
                                isLast ? 'Start using Taskflow' : 'Continue',
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WelcomeStep extends StatelessWidget {
  const _WelcomeStep();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 36, 24, 24),
      child: Column(
        children: [
          const AssistantOrb(size: 132),
          const SizedBox(height: 34),
          Text(
            'Your day, with a voice',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.9,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            'Taskflow now has an assistant that can help you plan tasks, hear '
            'your todos, and stay on top of deadlines — all backed by the same '
            'account you already use.',
            style: theme.textTheme.bodyLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.5,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 30),
          const _FeatureTile(
            icon: Icons.bolt_rounded,
            title: 'Personalized feel',
            message: 'Choose how your assistant looks and sounds.',
          ),
          const SizedBox(height: 12),
          const _FeatureTile(
            icon: Icons.sync_rounded,
            title: 'Already in sync',
            message: 'Your existing tasks and dashboard are ready to go.',
          ),
          const SizedBox(height: 12),
          const _FeatureTile(
            icon: Icons.shield_outlined,
            title: 'Private by default',
            message: 'Your session token stays in Android secure storage.',
          ),
        ],
      ),
    );
  }
}

class _IdentityStep extends StatelessWidget {
  const _IdentityStep({
    required this.nameController,
    required this.wakeWordProfile,
    required this.onWakeWordChanged,
  });

  final TextEditingController nameController;
  final String wakeWordProfile;
  final ValueChanged<String> onWakeWordChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Name your assistant', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'The display name is what you will see in the app. It can be '
            'anything you like.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameController,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 40,
                  decoration: const InputDecoration(
                    labelText: 'Assistant display name',
                    prefixIcon: Icon(Icons.badge_outlined),
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Suggestions',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final name in suggestedAssistantNames)
                      ActionChip(
                        label: Text(name),
                        onPressed: () {
                          nameController.text = name;
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 26),
          Text('Wake-word profile', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(
            'The spoken wake word needs a matching detection model. It is '
            'separate from the display name.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          for (final profile in wakeWordProfiles)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _WakeWordTile(
                option: profile,
                selected: profile.id == wakeWordProfile,
                onTap: () => onWakeWordChanged(profile.id),
              ),
            ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 20,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    hasBuiltInWakeWordModel(wakeWordProfile)
                        ? 'This keyword ships with the on-device engine. '
                              'Listening stays off until you enable it after setup.'
                        : 'This keyword is prepared once on this device, then '
                              'detected offline. Listening stays off until you enable it.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PreferencesStep extends StatelessWidget {
  const _PreferencesStep({
    required this.voiceEnabled,
    required this.voiceRepliesEnabled,
    required this.onVoiceEnabledChanged,
    required this.onVoiceRepliesChanged,
    required this.preferences,
    required this.onPreferencesChanged,
  });

  final bool voiceEnabled;
  final bool voiceRepliesEnabled;
  final ValueChanged<bool> onVoiceEnabledChanged;
  final ValueChanged<bool> onVoiceRepliesChanged;
  final NotificationPreferences preferences;
  final ValueChanged<NotificationPreferences> onPreferencesChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('How should it work?', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'Choose voice and notification defaults now. You can change these '
            'any time in Settings.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          SectionCard(
            child: Column(
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Voice input'),
                  subtitle: const Text('Enable speaking to the assistant'),
                  value: voiceEnabled,
                  onChanged: onVoiceEnabledChanged,
                ),
                const Divider(height: 24),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Spoken replies'),
                  subtitle: const Text('Let the assistant answer out loud'),
                  value: voiceRepliesEnabled,
                  onChanged: voiceEnabled ? onVoiceRepliesChanged : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Notifications', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Saved now; you can change these any time in Settings.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                _NotificationSwitch(
                  title: 'Task reminders',
                  value: preferences.taskReminders,
                  onChanged: (value) => onPreferencesChanged(
                    preferences.copyWith(taskReminders: value),
                  ),
                ),
                _NotificationSwitch(
                  title: 'Alarms',
                  value: preferences.alarms,
                  onChanged: (value) =>
                      onPreferencesChanged(preferences.copyWith(alarms: value)),
                ),
                _NotificationSwitch(
                  title: 'Todo nudges',
                  value: preferences.todoNudges,
                  onChanged: (value) => onPreferencesChanged(
                    preferences.copyWith(todoNudges: value),
                  ),
                ),
                _NotificationSwitch(
                  title: 'Daily summary',
                  value: preferences.dailySummary,
                  onChanged: (value) => onPreferencesChanged(
                    preferences.copyWith(dailySummary: value),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const MicrophonePermissionTile(),
        ],
      ),
    );
  }
}

class _NotificationSwitch extends StatelessWidget {
  const _NotificationSwitch({
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _FeatureTile extends StatelessWidget {
  const _FeatureTile({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SectionCard(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: scheme.primary, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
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

class _WakeWordTile extends StatelessWidget {
  const _WakeWordTile({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final WakeWordProfileOption option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : scheme.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected
                  ? scheme.primary.withValues(alpha: 0.5)
                  : scheme.outlineVariant.withValues(alpha: 0.6),
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '“${option.label}”',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              if (selected) Icon(Icons.check_rounded, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}
