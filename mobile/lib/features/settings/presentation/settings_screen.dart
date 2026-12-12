import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/config/app_config.dart';
import '../../../core/models/assistant_profile.dart';
import '../../../core/notifications/notification_service.dart';
import '../../../core/utils/date_formatters.dart';
import '../../../core/utils/wake_word_profiles.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/assistant_orb.dart';
import '../../../core/widgets/error_banner.dart';
import '../../../core/widgets/microphone_permission_tile.dart';
import '../../../core/widgets/section_card.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../assistant/presentation/voice_assistant_controller.dart';
import '../../assistant/presentation/wake_word_status.dart';
import '../../onboarding/presentation/assistant_profile_controller.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<void> _update(BuildContext context, Map<String, dynamic> changes) async {
    final controller = context.read<AssistantProfileController>();
    final saved = await controller.update(changes);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(saved ? 'Settings saved.' : controller.error ?? 'Could not save.')));
  }

  Future<void> _signOut(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text('Your tasks stay safe in your Taskflow account. You can sign back in any time.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Sign out')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await context.read<AuthController>().logout();
  }

  Future<void> _openIdentityEditor(BuildContext context, AssistantProfile profile) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (_) => _IdentitySheet(profile: profile),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final auth = context.watch<AuthController>();
    final assistant = context.watch<AssistantProfileController>();
    final voice = context.watch<VoiceAssistantController>();
    final profile = assistant.profile;
    final user = auth.user;
    final saving = assistant.saving;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent, titleSpacing: 20, title: Text('Settings', style: theme.textTheme.titleLarge)),
      body: AppBackdrop(
        child: SafeArea(
          top: false,
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 110),
            children: [
              if (assistant.error != null) ...[ErrorBanner(message: assistant.error!), const SizedBox(height: 16)],
              SectionCard(
                child: Row(children: [
                  Container(width: 56, height: 56, alignment: Alignment.center, decoration: BoxDecoration(color: scheme.primaryContainer, shape: BoxShape.circle), child: Text(initialsFor(user?.name ?? 'Taskflow'), style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w800))),
                  const SizedBox(width: 14),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(user?.name ?? 'Taskflow user', style: theme.textTheme.titleMedium), const SizedBox(height: 2), Text(user?.email ?? '', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))])),
                  Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4), decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(99)), child: Text('Synced', style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w700))),
                ]),
              ),
              const SizedBox(height: 20),
              if (profile != null) ...[
                const _SectionTitle(title: 'Assistant', subtitle: 'Identity and voice defaults'),
                const SizedBox(height: 10),
                SectionCard(child: Column(children: [
                  Row(children: [
                    const AssistantOrb(size: 52, animate: false),
                    const SizedBox(width: 14),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(profile.displayName, style: theme.textTheme.titleMedium), const SizedBox(height: 2), Text('Wake word: “${wakeWordLabel(profile.wakeWordProfile)}”', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))])),
                    IconButton(tooltip: 'Edit assistant identity', onPressed: saving ? null : () => _openIdentityEditor(context, profile), icon: const Icon(Icons.edit_outlined)),
                  ]),
                  const Divider(height: 26),
                  SwitchListTile.adaptive(contentPadding: EdgeInsets.zero, title: const Text('Voice input'), subtitle: const Text('Allow speaking to the assistant'), value: profile.voiceEnabled, onChanged: saving ? null : (value) => _update(context, {'voiceEnabled': value})),
                  SwitchListTile.adaptive(contentPadding: EdgeInsets.zero, title: const Text('Spoken replies'), subtitle: const Text('Answer out loud'), value: profile.voiceRepliesEnabled, onChanged: saving || !profile.voiceEnabled ? null : (value) => _update(context, {'voiceRepliesEnabled': value})),
                ])),
                const SizedBox(height: 20),
                _WakeWordCard(profile: profile),
                const SizedBox(height: 20),
                const _SectionTitle(title: 'Notifications', subtitle: 'Preferences saved to your account'),
                const SizedBox(height: 10),
                SectionCard(padding: const EdgeInsets.fromLTRB(20, 6, 20, 6), child: Column(children: [
                  _NotificationTile(title: 'Task reminders', value: profile.notificationPreferences.taskReminders, enabled: !saving, onChanged: (value) => _update(context, {'notificationPreferences': profile.notificationPreferences.copyWith(taskReminders: value).toJson()})),
                  _NotificationTile(title: 'Alarms', value: profile.notificationPreferences.alarms, enabled: !saving, onChanged: (value) => _update(context, {'notificationPreferences': profile.notificationPreferences.copyWith(alarms: value).toJson()})),
                  _NotificationTile(title: 'Todo nudges', value: profile.notificationPreferences.todoNudges, enabled: !saving, onChanged: (value) => _update(context, {'notificationPreferences': profile.notificationPreferences.copyWith(todoNudges: value).toJson()})),
                  _NotificationTile(title: 'Daily summary', value: profile.notificationPreferences.dailySummary, enabled: !saving, onChanged: (value) => _update(context, {'notificationPreferences': profile.notificationPreferences.copyWith(dailySummary: value).toJson()})),
                ])),
                const SizedBox(height: 20),
              ],
              const _SectionTitle(title: 'Permissions', subtitle: 'Notifications, alarms, and microphone'),
              const SizedBox(height: 10),
              const MicrophonePermissionTile(),
              const SizedBox(height: 10),
              const _NotificationPermissionTile(),
              const SizedBox(height: 20),
              const _SectionTitle(title: 'About'),
              const SizedBox(height: 10),
              SectionCard(child: Column(children: [
                const _AboutRow(icon: Icons.info_outline_rounded, label: 'Version', value: AppConfig.appVersion),
                const Divider(height: 24),
                _AboutRow(icon: Icons.graphic_eq_rounded, label: 'Wake-word listening', value: voice.continuous ? 'Listening' : 'Off'),
                const Divider(height: 24),
                const _AboutRow(icon: Icons.cloud_done_outlined, label: 'Task sync', value: 'Taskflow account'),
              ])),
              const SizedBox(height: 24),
              OutlinedButton.icon(onPressed: () => _signOut(context), style: OutlinedButton.styleFrom(foregroundColor: scheme.error, side: BorderSide(color: scheme.error.withValues(alpha: 0.5))), icon: const Icon(Icons.logout_rounded), label: const Text('Sign out')),
              const SizedBox(height: 12),
              Text('Taskflow Mobile · Phase 3 voice assistant', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant), textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}

class _NotificationPermissionTile extends StatefulWidget {
  const _NotificationPermissionTile();
  @override
  State<_NotificationPermissionTile> createState() => _NotificationPermissionTileState();
}

class _NotificationPermissionTileState extends State<_NotificationPermissionTile> {
  bool? _enabled;
  bool? _exact;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final service = context.read<NotificationService>();
    final enabled = await service.areNotificationsEnabled();
    final exact = await service.canScheduleExactAlarms();
    if (!mounted) return;
    setState(() { _enabled = enabled; _exact = exact; });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = context.read<NotificationService>();
    return SectionCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Icon(Icons.notifications_active_outlined, color: scheme.primary), const SizedBox(width: 12), Expanded(child: Text('Notifications & alarms', style: theme.textTheme.titleSmall)), TextButton(onPressed: _load, child: const Text('Refresh'))]),
      const SizedBox(height: 6),
      Text('Notifications: ${_enabled == null ? 'checking…' : (_enabled! ? 'allowed' : 'not allowed')}. Exact alarms: ${_exact == null ? 'checking…' : (_exact! ? 'allowed' : 'not allowed')}.', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonal(onPressed: () async { await service.requestPermission(); await _load(); }, child: const Text('Allow notifications')),
        OutlinedButton(onPressed: () async { await service.requestExactAlarmPermission(); await _load(); }, child: const Text('Allow exact alarms')),
      ]),
      const SizedBox(height: 8),
      Text('Some Android devices also restrict background alarms. If reminders are late, disable battery optimization for Taskflow in system settings.', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
    ]));
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, this.subtitle});
  final String title;
  final String? subtitle;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: Theme.of(context).textTheme.titleMedium),
      if (subtitle != null) Text(subtitle!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
    ]);
  }
}

class _WakeWordCard extends StatelessWidget {
  const _WakeWordCard({required this.profile});

  final AssistantProfile profile;

  Future<void> _toggle(
    BuildContext context,
    VoiceAssistantController voice,
    bool enabled,
  ) async {
    final started = await voice.setListening(enabled);
    if (!context.mounted || started || !enabled) return;
    final message = voice.error;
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
    final voice = context.watch<VoiceAssistantController>();
    final canToggle =
        profile.voiceEnabled && !voice.provisioning && voice.platformSupported;
    return SectionCard(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Wake-word listening'),
            subtitle: Text(
              !profile.voiceEnabled
                  ? 'Turn on Voice input above first.'
                  : voice.hasAccessKey
                  ? 'Runs in a foreground service; detection stays on this device.'
                  : 'Needs a Picovoice access key at build time. Push-to-talk still works.',
            ),
            value: voice.continuous,
            onChanged: canToggle
                ? (value) => _toggle(context, voice, value)
                : null,
          ),
          const Divider(height: 18),
          WakeWordStatusRow(controller: voice),
          if (voice.lastWakeAt != null) ...[
            const SizedBox(height: 10),
            Text(
              'Last wake word: ${formatTime(voice.lastWakeAt!)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (voice.error != null) ...[
            const SizedBox(height: 10),
            Text(
              voice.error!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
        ],
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({required this.title, required this.value, required this.enabled, required this.onChanged});
  final String title;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) {
    return SwitchListTile.adaptive(contentPadding: EdgeInsets.zero, dense: true, title: Text(title), value: value, onChanged: enabled ? onChanged : null);
  }
}

class _AboutRow extends StatelessWidget {
  const _AboutRow({required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(children: [
      Icon(icon, size: 20, color: scheme.onSurfaceVariant),
      const SizedBox(width: 12),
      Expanded(child: Text(label, style: Theme.of(context).textTheme.bodyMedium)),
      Text(value, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600)),
    ]);
  }
}

class _IdentitySheet extends StatefulWidget {
  const _IdentitySheet({required this.profile});
  final AssistantProfile profile;
  @override
  State<_IdentitySheet> createState() => _IdentitySheetState();
}

class _IdentitySheetState extends State<_IdentitySheet> {
  late final TextEditingController _nameController;
  late String _wakeWordProfile;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.profile.displayName);
    _wakeWordProfile = widget.profile.wakeWordProfile;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    if (name.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Display name must be at least 2 characters.')));
      return;
    }
    setState(() => _saving = true);
    final controller = context.read<AssistantProfileController>();
    final saved = await controller.update({'displayName': name, 'wakeWordProfile': _wakeWordProfile});
    if (!mounted) return;
    setState(() => _saving = false);
    if (saved) {
      Navigator.of(context).pop();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(controller.error ?? 'Could not save changes.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(child: Container(width: 44, height: 4, decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(99)))),
            const SizedBox(height: 18),
            Row(children: [Expanded(child: Text('Assistant identity', style: theme.textTheme.titleLarge)), IconButton(tooltip: 'Close', onPressed: _saving ? null : () => Navigator.of(context).pop(), icon: const Icon(Icons.close_rounded))]),
            const SizedBox(height: 8),
            TextField(controller: _nameController, textCapitalization: TextCapitalization.words, maxLength: 40, decoration: const InputDecoration(labelText: 'Display name', prefixIcon: Icon(Icons.badge_outlined), counterText: '')),
            const SizedBox(height: 18),
            Text('Wake-word profile', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text('Display name and spoken wake word are separate. Changing the name never changes the wake word.', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final option in wakeWordProfiles)
                ChoiceChip(label: Text(option.label), selected: option.id == _wakeWordProfile, onSelected: _saving ? null : (_) => setState(() => _wakeWordProfile = option.id)),
            ]),
            const SizedBox(height: 24),
            FilledButton(onPressed: _saving ? null : _save, child: _saving ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)) : const Text('Save changes')),
          ]),
        ),
      ),
    );
  }
}
