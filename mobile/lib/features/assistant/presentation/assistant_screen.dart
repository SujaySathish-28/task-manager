import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/utils/wake_word_profiles.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/assistant_orb.dart';
import '../../../core/widgets/contacts_permission_tile.dart';
import '../../../core/widgets/error_banner.dart';
import '../../../core/widgets/microphone_permission_tile.dart';
import '../../../core/widgets/section_card.dart';
import '../../onboarding/presentation/assistant_profile_controller.dart';
import '../data/local_model_manifest.dart';
import '../data/local_model_manager.dart';
import '../data/voice_api.dart';
import '../data/voice_platform.dart';
import 'voice_assistant_controller.dart';
import 'wake_word_status.dart';

/// Voice console for Phase 3: wake-word listening, push-to-talk, typed
/// fallback, and the spoken conversation.
class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key, this.onOpenSettings});

  final VoidCallback? onOpenSettings;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  int _lastTurnCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<VoiceAssistantController>().refreshModelStatus();
    });
  }

  @override
  void dispose() {
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToConversation() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _sendTypedCommand(VoiceAssistantController controller) async {
    final text = _textController.text.trim();
    if (text.isEmpty || controller.busy) return;
    _textController.clear();
    await controller.sendTextCommand(text);
  }

  Future<void> _toggleListening(
    VoiceAssistantController controller,
    bool enabled,
  ) async {
    final started = await controller.setListening(enabled);
    if (!mounted || started || !enabled) return;
    final message = controller.error;
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = context.watch<AssistantProfileController>().profile;
    final controller = context.watch<VoiceAssistantController>();
    final displayName = profile?.displayName ?? controller.displayName;
    final keyword = wakeWordLabel(
      profile?.wakeWordProfile ?? controller.keyword,
    );
    final phase = controller.phase;

    final turnCount = controller.turns.length;
    if (turnCount != _lastTurnCount) {
      _lastTurnCount = turnCount;
      _scrollToConversation();
    }

    final starting = phase == VoiceAssistantPhase.starting;
    final capturing = phase == VoiceAssistantPhase.capturing;
    final thinking = phase == VoiceAssistantPhase.thinking;
    final speaking = phase == VoiceAssistantPhase.speaking;
    final stopCurrent = thinking || speaking;

    final actionLabel = capturing
        ? 'Done'
        : stopCurrent
        ? 'Cancel'
        : starting
        ? 'Starting…'
        : 'Talk now';
    final actionIcon = capturing
        ? Icons.check_rounded
        : stopCurrent
        ? Icons.stop_rounded
        : Icons.mic_rounded;
    final actionEnabled = !starting && !controller.sending;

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
            onPressed: widget.onOpenSettings,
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
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 110),
            children: [
              Center(
                child: Column(
                  children: [
                    AssistantOrb(
                      size: 118,
                      animate: phase != VoiceAssistantPhase.off,
                      icon: _orbIcon(phase),
                    ),
                    const SizedBox(height: 20),
                    _StatusChip(phase: phase),
                    const SizedBox(height: 8),
                    Text(
                      'Stage: ${_pipelineStageLabel(controller.pipelineState)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        letterSpacing: 0.4,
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
                      'Wake word “$keyword” · detected on this device',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              if (controller.error != null) ...[
                ErrorBanner(message: controller.error!),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: controller.clearError,
                    child: const Text('Dismiss'),
                  ),
                ),
                const SizedBox(height: 4),
              ],
              if (controller.notice != null) ...[
                _NoticeBar(
                  message: controller.notice!,
                  onDismiss: controller.clearNotice,
                ),
                const SizedBox(height: 12),
              ],
              if (!controller.microphoneGranted && controller.initialized) ...[
                SectionCard(
                  child: Row(
                    children: [
                      Icon(
                        Icons.mic_off_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Microphone access is off. Allow it below to use '
                          'wake words and spoken commands.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              FilledButton.icon(
                onPressed: actionEnabled
                    ? () {
                        if (capturing) {
                          controller.stopCaptureEarly();
                        } else if (stopCurrent) {
                          controller.cancel();
                        } else {
                          controller.pushToTalk();
                        }
                      }
                    : null,
                icon: Icon(actionIcon),
                label: Text(actionLabel),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
              ),
              const SizedBox(height: 20),
              SectionCard(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Wake-word listening'),
                      subtitle: const Text(
                        'Always-on listening runs in a foreground service. '
                        '“Hey Jarvis” is detected fully on-device and audio is '
                        'never uploaded.',
                      ),
                      value: controller.continuous,
                      onChanged: !controller.platformSupported
                          ? null
                          : (value) => _toggleListening(controller, value),
                    ),
                    const Divider(height: 22),
                    WakeWordStatusRow(controller: controller),
                    if (!controller.platformSupported) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Voice controls are available in the Android app only.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (controller.modelManager != null) ...[
                const SizedBox(height: 16),
                _ModelDownloadsCard(controller: controller),
              ],
              if (controller.pendingConfirmation != null) ...[
                const SizedBox(height: 16),
                _PendingConfirmationCard(
                  controller: controller,
                  pending: controller.pendingConfirmation!,
                ),
              ],
              if (controller.deviceConfirmation != null) ...[
                const SizedBox(height: 16),
                _DeviceConfirmationCard(
                  controller: controller,
                  pending: controller.deviceConfirmation!,
                ),
              ],
              if (controller.contactChoices != null) ...[
                const SizedBox(height: 16),
                _ContactChoicesCard(
                  controller: controller,
                  choices: controller.contactChoices!,
                ),
              ],
              const SizedBox(height: 20),
              SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Conversation',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        if (controller.turns.isNotEmpty)
                          TextButton(
                            onPressed: controller.clearConversation,
                            child: const Text('Clear'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (controller.turns.isEmpty &&
                        controller.partialTranscript.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Text(
                          'Say “$keyword”, tap Talk now, or type a command. '
                          'Try “What are my priorities today?”, “Open YouTube”, '
                          'or “Call Mom”.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ),
                    for (final turn in controller.turns)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _TurnBubble(
                          text: turn.text,
                          isUser: turn.role == VoiceTurnRole.user,
                        ),
                      ),
                    if (controller.partialTranscript.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _TurnBubble(
                          text: controller.partialTranscript,
                          isUser: true,
                          muted: true,
                        ),
                      ),
                    if (capturing && controller.partialTranscript.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'Listening…',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (speaking)
                      Row(
                        children: [
                          Icon(
                            Icons.volume_up_rounded,
                            size: 16,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Speaking the reply…',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.primary,
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _textController,
                            enabled: !controller.busy,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _sendTypedCommand(controller),
                            decoration: const InputDecoration(
                              hintText: 'Or type a command…',
                              prefixIcon: Icon(Icons.keyboard_alt_outlined),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          tooltip: 'Send command',
                          onPressed: controller.busy
                              ? null
                              : () => _sendTypedCommand(controller),
                          icon: const Icon(Icons.send_rounded),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const MicrophonePermissionTile(
                description:
                    'Required for wake words and speech capture. You can '
                    'revoke it at any time in Android Settings.',
              ),
              const SizedBox(height: 12),
              const ContactsPermissionTile(),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _orbIcon(VoiceAssistantPhase phase) {
  return switch (phase) {
    VoiceAssistantPhase.starting => Icons.hourglass_top_rounded,
    VoiceAssistantPhase.listening => Icons.graphic_eq_rounded,
    VoiceAssistantPhase.capturing => Icons.mic_rounded,
    VoiceAssistantPhase.thinking => Icons.auto_awesome_rounded,
    VoiceAssistantPhase.speaking => Icons.volume_up_rounded,
    VoiceAssistantPhase.off => Icons.auto_awesome_rounded,
    VoiceAssistantPhase.waitingForFollowUp => Icons.reply_rounded,
    VoiceAssistantPhase.error => Icons.error_rounded,
  };
}

String _pipelineStageLabel(LocalPipelineState state) {
  return switch (state) {
    LocalPipelineState.idle => 'idle',
    LocalPipelineState.wakeWordListening => 'wake-word listening',
    LocalPipelineState.wakeWordDetected => 'wake word detected',
    LocalPipelineState.activating => 'activating assistant',
    LocalPipelineState.listening => 'listening',
    LocalPipelineState.transcribing => 'transcribing on device',
    LocalPipelineState.thinking => 'thinking on device',
    LocalPipelineState.executingAction => 'executing device action',
    LocalPipelineState.speaking => 'speaking on device',
    LocalPipelineState.waitingForFollowUp => 'waiting for follow-up',
    LocalPipelineState.error => 'error',
  };
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  final mb = bytes / (1024 * 1024);
  if (mb >= 100) return '${mb.toStringAsFixed(0)} MB';
  return '${mb.toStringAsFixed(1)} MB';
}

class _ModelDownloadsCard extends StatelessWidget {
  const _ModelDownloadsCard({required this.controller});

  final VoiceAssistantController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final manager = controller.modelManager;
    if (manager == null) return const SizedBox.shrink();
    final specs = manager.specs
        .where((spec) => !spec.bundled && spec.downloadable)
        .toList(growable: false);
    final allReady = specs.every((spec) => manager.isReady(spec.id));

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.memory_rounded, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'On-device models',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: allReady ? null : controller.downloadAllModels,
                child: const Text('Download all'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Whisper, Piper, Silero VAD, and the GGUF language model are '
            'downloaded to this phone on first use and never leave the device.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 8),
          for (final spec in specs) ...[
            const Divider(height: 20),
            _ModelRow(controller: controller, spec: spec),
          ],
          const SizedBox(height: 6),
          Text(
            'Total installed size: ~${_formatBytes(totalLocalModelInstalledBytes)}. '
            'The wake-word detector is bundled in the APK.',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({required this.controller, required this.spec});

  final VoiceAssistantController controller;
  final LocalModelSpec spec;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final manager = controller.modelManager!;
    final state = manager.stateFor(spec.id);
    final ready = state.status == LocalModelInstallStatus.ready;
    final inProgress =
        state.status == LocalModelInstallStatus.downloading ||
        state.status == LocalModelInstallStatus.extracting ||
        state.status == LocalModelInstallStatus.verifying ||
        state.status == LocalModelInstallStatus.checking;

    final String subtitle;
    if (state.status == LocalModelInstallStatus.downloading &&
        state.totalBytes > 0) {
      subtitle =
          '${state.message ?? 'Downloading…'} '
          '${_formatBytes(state.receivedBytes)} / '
          '${_formatBytes(state.totalBytes)}';
    } else if (state.status == LocalModelInstallStatus.error) {
      subtitle = state.message ?? 'Download failed.';
    } else if (ready) {
      subtitle = 'Ready · ${_formatBytes(spec.installedBytes)} installed';
    } else {
      subtitle =
          '${state.message ?? 'Not downloaded'} · '
          '${_formatBytes(spec.downloadBytes)} download';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    spec.title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    spec.description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: state.status == LocalModelInstallStatus.error
                          ? scheme.error
                          : ready
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (ready)
              Icon(Icons.check_circle_rounded, color: scheme.primary)
            else if (inProgress)
              const Padding(
                padding: EdgeInsets.all(8),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              )
            else
              TextButton(
                onPressed: () => controller.downloadModel(spec.id),
                child: Text(
                  state.status == LocalModelInstallStatus.error
                      ? 'Retry'
                      : 'Download',
                ),
              ),
          ],
        ),
        if (inProgress) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: state.progress <= 0 ? null : state.progress.clamp(0.0, 1.0),
            minHeight: 6,
            borderRadius: BorderRadius.circular(99),
          ),
        ],
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.phase});

  final VoiceAssistantPhase phase;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (label, color) = switch (phase) {
      VoiceAssistantPhase.off => ('NOT LISTENING', scheme.onSurfaceVariant),
      VoiceAssistantPhase.starting => ('STARTING', scheme.primary),
      VoiceAssistantPhase.listening => ('LISTENING', scheme.primary),
      VoiceAssistantPhase.capturing => ('LISTENING TO YOU', scheme.tertiary),
      VoiceAssistantPhase.thinking => ('THINKING', scheme.secondary),
      VoiceAssistantPhase.speaking => ('SPEAKING', scheme.secondary),
      VoiceAssistantPhase.waitingForFollowUp => ('WAITING FOR FOLLOW-UP', scheme.secondary),
      VoiceAssistantPhase.error => ('ERROR', scheme.error),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 7),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingConfirmationCard extends StatelessWidget {
  const _PendingConfirmationCard({
    required this.controller,
    required this.pending,
  });

  final VoiceAssistantController controller;
  final PendingVoiceConfirmation pending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.gpp_maybe_rounded, color: scheme.tertiary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Confirm this action',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            pending.description.isEmpty
                ? 'The assistant needs permission before it continues.'
                : pending.description,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: controller.busy
                      ? null
                      : () => controller.confirmPending(),
                  child: const Text('Confirm'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: controller.busy ? null : controller.dismissPending,
                  child: const Text('Not now'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeviceConfirmationCard extends StatelessWidget {
  const _DeviceConfirmationCard({
    required this.controller,
    required this.pending,
  });

  final VoiceAssistantController controller;
  final PendingDeviceConfirmation pending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isCall = pending.kind == DeviceConfirmationKind.call;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isCall
                    ? Icons.phone_in_talk_rounded
                    : Icons.delete_outline_rounded,
                color: scheme.tertiary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  pending.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            pending.description,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
          ),
          if (!isCall) ...[
            const SizedBox(height: 6),
            Text(
              'Android’s own confirmation dialog will appear next. The app '
              'is not removed silently.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: controller.busy
                      ? null
                      : () => controller.confirmDeviceConfirmation(),
                  child: Text(isCall ? 'Open dialer' : 'Continue'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: controller.busy
                      ? null
                      : controller.dismissDeviceConfirmation,
                  child: const Text('Not now'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ContactChoicesCard extends StatelessWidget {
  const _ContactChoicesCard({required this.controller, required this.choices});

  final VoiceAssistantController controller;
  final ContactChoices choices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.contacts_rounded, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  choices.forCalling
                      ? 'Choose a contact to call'
                      : 'Matching contacts',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            choices.forCalling
                ? 'Multiple contacts matched “${choices.query}”. Pick one to '
                      'continue to call confirmation.'
                : 'Contacts matching “${choices.query}”.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          for (final contact in choices.contacts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: CircleAvatar(
                backgroundColor: scheme.primaryContainer,
                foregroundColor: scheme.onPrimaryContainer,
                child: Text(
                  contact.name.trim().isEmpty
                      ? '?'
                      : contact.name.trim().substring(0, 1).toUpperCase(),
                ),
              ),
              title: Text(contact.name),
              subtitle: Text(
                [
                  contact.number,
                  if (contact.label.isNotEmpty) contact.label,
                ].join(' · '),
              ),
              trailing: choices.forCalling
                  ? Icon(Icons.chevron_right_rounded, color: scheme.primary)
                  : null,
              onTap: choices.forCalling
                  ? () => controller.selectContactForCall(contact)
                  : null,
            ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: controller.dismissContactChoices,
              child: const Text('Close'),
            ),
          ),
        ],
      ),
    );
  }
}

class _TurnBubble extends StatelessWidget {
  const _TurnBubble({
    required this.text,
    required this.isUser,
    this.muted = false,
  });

  final String text;
  final bool isUser;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = isUser
        ? scheme.primaryContainer.withValues(alpha: muted ? 0.45 : 0.85)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.9);
    final foreground = isUser ? scheme.onPrimaryContainer : scheme.onSurface;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isUser ? 16 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 16),
          ),
        ),
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: foreground, height: 1.4),
        ),
      ),
    );
  }
}

class _NoticeBar extends StatelessWidget {
  const _NoticeBar({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 20,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSecondaryContainer),
            ),
          ),
          IconButton(
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: scheme.onSecondaryContainer,
            ),
          ),
        ],
      ),
    );
  }
}
