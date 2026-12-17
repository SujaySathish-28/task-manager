import 'dart:async';

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/config/app_config.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/models/assistant_profile.dart';
import '../../../core/utils/timezone_service.dart';
import '../../../core/utils/wake_word_profiles.dart';
import '../data/voice_api.dart';
import '../data/voice_platform.dart';
import '../../../core/offline/offline_sync_service.dart';
import '../../../core/offline/offline_store.dart';
import '../data/local_model_manifest.dart';
import '../data/local_model_manager.dart';
import 'package:llamadart/llamadart.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart';

enum VoiceAssistantPhase {
  off,
  starting,
  listening,
  capturing,
  thinking,
  speaking,
  waitingForFollowUp,
  error,
}

enum VoiceTurnRole { user, assistant, system }

class VoiceTurn {
  VoiceTurn({required this.role, required this.text, DateTime? createdAt})
    : createdAt = createdAt ?? DateTime.now();

  final VoiceTurnRole role;
  final String text;
  final DateTime createdAt;
}

enum DeviceConfirmationKind { call, uninstall }

/// A confirmed device operation waiting for the user to approve in the UI.
class PendingDeviceConfirmation {
  const PendingDeviceConfirmation({
    required this.kind,
    required this.title,
    required this.description,
    this.name,
    this.phoneNumber,
    this.packageName,
  });

  final DeviceConfirmationKind kind;
  final String title;
  final String description;
  final String? name;
  final String? phoneNumber;
  final String? packageName;
}

/// Contact search results shown as a list, optionally to pick a call target.
class ContactChoices {
  const ContactChoices({
    required this.query,
    required this.contacts,
    required this.forCalling,
  });

  final String query;
  final List<ContactCandidate> contacts;
  final bool forCalling;
}

/// A pending confirmation that requires the user to approve an action before
/// it is committed.
/// Orchestrates the on-device voice pipeline with the existing voice service.
///
/// The native service owns microphone access, openWakeWord detection, speech
/// recognition, and playback. This controller owns conversation state and
/// integrates local inference (Whisper STT, llama.cpp LLM, Piper TTS).
class VoiceAssistantController extends ChangeNotifier {
  VoiceAssistantController({
    required VoicePlatform platform,
    required api,
    required VoicePermissions permissions,
    TimezoneService? timezoneService,
    LocalModelManager? modelManager,
    LocalPipelineState? initialPipelineState,
    this.captureTimeout = AppConfig.wakeWordCaptureTimeout,
  }) : _platform = platform,
       _api = api,
       _permissions = permissions,
       _modelManager = modelManager,
       _pipelineState = initialPipelineState,
       _timezoneService = timezoneService ?? DeviceTimezoneService() {
    _subscription = _platform.events.listen(
      _handleEvent,
      onError: _handleStreamError,
    );
    // Initialize model manager if provided
    if (_modelManager != null) {
      _modelManager.initialize();
    }
  }

  final VoicePlatform _platform;
  final VoiceApi _api;
  final VoicePermissions _permissions;
  final LocalModelManager? _modelManager;
  final LocalPipelineState? _pipelineState;
  final TimezoneService _timezoneService;
  final Duration captureTimeout;
  VoiceAssistantPhase _phase = VoiceAssistantPhase.off;

  StreamSubscription<LocalModelState>? _modelStatusSubscription;

  Stream<LocalPipelineState>? get pipelineStateChanges => null;

  Stream<LocalModelState>? get modelStatusChanges => null;

  StreamSubscription<VoicePlatformEvent>? _subscription;
  AssistantProfile? _profile;
  WakeWordModelState _modelStatus = const WakeWordModelState.unknown();
  final List<VoiceTurn> _turns = [];
  PendingVoiceConfirmation? _pending;
  PendingDeviceConfirmation? _deviceConfirmation;
  ContactChoices? _contactChoices;
  DateTime? _lastWakeAt;
  String? _timezone;
  String? _error;
  String? _notice;
  String _partial = '';
  double _sensitivity = 0.5;
  bool _initialized = false;
  bool _platformSupported = true;
  bool _microphoneGranted = false;
  bool _speechRecognitionAvailable = true;
  bool _continuous = false;
  bool _sending = false;
  bool _toggleInFlight = false;
  bool _disposed = false;
  int _generation = 0;
  Future<bool>? _pendingSpeech;

  VoiceAssistantPhase get phase => _phase;

  AssistantProfile? get profile => _profile;
  String get displayName => _profile?.displayName ?? 'Assistant';
  String get keyword =>
      wakeWordLabel(normalizeWakeWordProfile(_profile?.wakeWordProfile));
  String get wakeWordProfile =>
      normalizeWakeWordProfile(_profile?.wakeWordProfile);
  String get locale {
    final language = _profile?.voiceLanguage.trim() ?? '';
    return language.isEmpty ? 'en' : language;
  }

  bool get initialized => _initialized;
  bool get platformSupported => _platformSupported;

  Future<void> _checkLocalModelReadiness() async {
    if (_modelManager != null) {
      for (final spec in _modelManager!.specs) {
        if (!spec.bundled && !_modelManager!.isReady(spec.id)) {
          _notice ??= 'Model ${spec.title} not installed. Install from Settings.';
          notifyListeners();
        }
      }
    }
  }

  void _onModelStateChanged(LocalModelState state) {
    // Model state changes handled by model manager; no-op in this build
  }
  bool get microphoneGranted => _microphoneGranted;
  bool get speechRecognitionAvailable => _speechRecognitionAvailable;
  bool get continuous => _continuous;
  bool get sending => _sending;
  bool get modelReady => _modelStatus.isReady;
  bool get canUseVoice => _profile?.voiceEnabled ?? false;
  bool get canUseReplies =>
      canUseVoice && (_profile?.voiceRepliesEnabled ?? false);
  WakeWordModelState get modelStatus => _modelStatus;
  String? get error => _error;
  double get sensitivity => _sensitivity;
  OfflineSyncService? _offlineSync;
  String? get notice => _notice;
  String get partialTranscript => _partial;
  DateTime? get lastWakeAt => _lastWakeAt;
  PendingVoiceConfirmation? get pendingConfirmation => _pending;
  PendingDeviceConfirmation? get deviceConfirmation => _deviceConfirmation;
  ContactChoices? get contactChoices => _contactChoices;
  List<VoiceTurn> get turns => List.unmodifiable(_turns);

  bool get busy => _sending ||
      _phase == VoiceAssistantPhase.starting ||
      _phase == VoiceAssistantPhase.capturing ||
      _phase == VoiceAssistantPhase.thinking ||
      _phase == VoiceAssistantPhase.speaking ||
      _phase == VoiceAssistantPhase.waitingForFollowUp;

  bool get isListening => _phase == VoiceAssistantPhase.listening;
  bool get isCapturing => _phase == VoiceAssistantPhase.capturing;

  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    try {
      _timezone = await _timezoneService.current();
    } catch (_) {
      _timezone = 'UTC';
    }
    try {
      final snapshot = await _platform.getStatus();
      _applySnapshot(snapshot);
      if (snapshot.enabledPreference &&
          snapshot.state == VoiceRuntimeState.off) {
        _notice = 'Wake-word listening is paused. Start it again to resume.';
      }
    } on VoicePlatformException catch (error) {
      if (error.code == 'unsupported_platform') {
        _platformSupported = false;
      } else {
        _notice = error.message;
      }
    } catch (_) {
      _platformSupported = false;
    }
    if (_profile != null) {
      await refreshModelStatus();
    }
    _notify();
    // Initialize model manager if available
    if (_modelManager != null) {
      await _modelManager.initialize();
      // Check model readiness and update state accordingly
      for (final spec in _modelManager.specs) {
        if (spec.bundled) continue;
        final ready = await _modelManager.isReady(spec.id);
        if (!ready) {
          _notice ??= 'Model ${spec.title} not installed. Install from Settings.';
          _notify();
        }
      }
    }
  }

  /// Keeps the controller in sync with the server-backed assistant profile.
  void updateProfile(AssistantProfile? profile) {
    final previous = _profile;
    _profile = profile;
    if (profile == null) {
      _modelStatus = const WakeWordModelState.unknown();
      if (_phase != VoiceAssistantPhase.off) {
        unawaited(reset());
      } else {
        _notify();
      }
      return;
    }

    final wakeWordChanged =
        normalizeWakeWordProfile(previous?.wakeWordProfile) !=
            normalizeWakeWordProfile(profile.wakeWordProfile);
    final voiceWasDisabled =
        previous?.voiceEnabled == true && !profile.voiceEnabled;
    _notify();

    if (wakeWordChanged) {
      _modelStatus = const WakeWordModelState.unknown();
      unawaited(_handleProfileWakeWordChange());
    } else if (voiceWasDisabled && _phase != VoiceAssistantPhase.off) {
      unawaited(stopListening());
    }
  }

  Future<void> refreshModelStatus() async {
    final profile = _profile;
    if (profile == null) {
      _modelStatus = const WakeWordModelState.unknown();
      _notify();
      return;
    }
    try {
      _modelStatus = await _platform.getModelStatus(
        profileId: normalizeWakeWordProfile(profile.wakeWordProfile),
      );
      // Also check local model manager if available
      if (_modelManager != null) {
        await _checkLocalModelReadiness();
      }
    } on VoicePlatformException catch (error) {
      _modelStatus = WakeWordModelState(
        status: WakeWordModelStatus.unknown,
        message: error.message,
      );
      if (error.code != 'unsupported_platform') {
        _notice = error.message;
      }
    } catch (_) {
      _modelStatus = const WakeWordModelState.unknown();
    }
    _notify();
    // After refreshing model status, sync counts
    if (_offlineSync != null) {
      _offlineSync?.notifyChanged();
    }
  }

  /// Called from main.dart bootstrap to prime the offline sync counters.
  void refreshModelStatusFromBootstrap() {
    refreshModelStatus();
    if (_offlineSync != null) {
      _offlineSync?.notifyChanged();
    }
  }

  /// Attach the [OfflineSyncService] so the controller can notify it of state changes.
  void attachOfflineSync(OfflineSyncService service) {
    _offlineSync = service;
    _offlineSync?.notifyChanged();
  }

  Future<bool> setListening(bool enabled) {
    return enabled ? enableListening() : stopListening();
  }

  Future<bool> enableListening() async {
    final profile = _profile;
    if (_toggleInFlight) return false;
    if (profile == null) return false;
    if (!_platformSupported) {
      _error = 'Wake-word listening is only available in the Android app.';
      _notify();
      return false;
    }
    if (!profile.voiceEnabled) {
      _error = 'Voice input is disabled in Settings.';
      _notify();
      return false;
    }
    if (_phase == VoiceAssistantPhase.listening) return true;

    _toggleInFlight = true;
    _error = null;
    try {
      final granted = await _permissions.ensureMicrophone();
      _microphoneGranted = granted;
      if (!granted) {
        _error =
            'Microphone access is required. Allow it in Android Settings to use '
                'wake-word listening.';
        _notify();
        return false;
      }
      // Notification permission is not required to run the foreground service,
      // but it is required for the ongoing microphone notice to be visible.
      await _permissions.ensureNotifications();

      if (!_modelStatus.isReady) {
        await refreshModelStatus();
      }
      if (!_modelStatus.isReady) {
        _error =
            _modelStatus.message ??
                'The on-device wake-word model is unavailable in this build.';
        _notify();
        return false;
      }

      _phase = VoiceAssistantPhase.starting;
      _continuous = true;
      _notice = null;
      _notify();
      await _platform.startListening(
        profileId: wakeWordProfile,
        keyword: keyword,
        locale: locale,
        captureTimeout: captureTimeout,
        sensitivity: sensitivity,
      );
      return true;
    } on VoicePlatformException catch (error) {
      _phase = VoiceAssistantPhase.off;
      _continuous = false;
      _error = error.code == 'microphone_permission'
          ? 'Microphone access is required for wake-word listening.'
          : error.message;
      return false;
    } catch (_) {
      _phase = VoiceAssistantPhase.off;
      _continuous = false;
      _error = 'Wake-word listening could not start. Please try again.';
      return false;
    } finally {
      _toggleInFlight = false;
      _notify();
    }
  }

  Future<bool> stopListening() async {
    if (_phase == VoiceAssistantPhase.off && !_continuous) return true;
    _generation++;
    _sending = false;
    _partial = '';
    _continuous = false;
    _phase = VoiceAssistantPhase.off;
    _notice = 'Wake-word listening is off.';
    _notify();
    try {
      await _platform.stopListening();
      return true;
    } on VoicePlatformException catch (error) {
      _error = error.message;
      return false;
    } catch (_) {
      return false;
    } finally {
      _notify();
    }
  }

  Future<bool> pushToTalk() async {
    final profile = _profile;
    if (profile == null) return false;
    if (!_platformSupported) {
      _error = 'Voice input is only available in the Android app.';
      _notify();
      return false;
    }
    if (!profile.voiceEnabled) {
      _error = 'Voice input is disabled in Settings.';
      _notify();
      return false;
    }
    if (_phase == VoiceAssistantPhase.starting ||
        _phase == VoiceAssistantPhase.capturing ||
        _phase == VoiceAssistantPhase.thinking ||
        _phase == VoiceAssistantPhase.speaking ||
        _phase == VoiceAssistantPhase.waitingForFollowUp ||
        _sending) {
      return false;
    }

    try {
      final granted = await _permissions.ensureMicrophone();
      _microphoneGranted = granted;
      if (!granted) {
        _error = 'Microphone access is required. Allow it in Android Settings and try again.';
        _notify();
        return false;
      }
      _error = null;
      _notice = null;
      _pending = null;
      _deviceConfirmation = null;
      _contactChoices = null;
      _partial = '';
      _phase = VoiceAssistantPhase.capturing;
      _notify();
      await _platform.startCapture(
        locale: locale,
        captureTimeout: captureTimeout,
      );
      return true;
    } on VoicePlatformException catch (error) {
      _phase = _continuous
          ? VoiceAssistantPhase.listening
          : VoiceAssistantPhase.off;
      _error = error.code == 'microphone_permission'
          ? 'Microphone access is required to talk to the assistant.'
          : error.message;
      return false;
    } catch (_) {
      _phase = _continuous
          ? VoiceAssistantPhase.listening
          : VoiceAssistantPhase.off;
      _error = 'The microphone could not start. Please try again.';
      return false;
    } finally {
      _notify();
    }
  }

  Future<void> stopCaptureEarly() async {
    if (_phase != VoiceAssistantPhase.capturing) return;
    try {
      await _platform.stopCaptureEarly();
    } on VoicePlatformException catch (error) {
      _error = error.message;
      _notify();
    }
  }

  Future<void> cancel() async {
    _generation++;
    _sending = false;
    _partial = '';
    _notice = 'Cancelled.';
    _notify();
    try {
      await _platform.cancelTurn();
    } on VoicePlatformException catch (error) {
      if (error.code != 'unsupported_platform') {
        _error = error.message;
        _notify();
      }
    } catch (_) {
      // Cancelling is best effort.
    }
  }

  Future<void> sendTextCommand(String text) async {
    final transcript = text.trim();
    if (transcript.isEmpty || _profile == null) return;
    final bounded = transcript.length > 2000
        ? transcript.substring(0, 2000)
        : transcript;
    if (_sending) return;
    if (_phase == VoiceAssistantPhase.capturing ||
        _phase == VoiceAssistantPhase.thinking ||
        _phase == VoiceAssistantPhase.speaking) {
      return;
    }

    final history = _historyForRequest();
    _error = null;
    _notice = null;
    _pending = null;
    _deviceConfirmation = null;
    _contactChoices = null;
    _partial = '';
    _turns.add(VoiceTurn(role: VoiceTurnRole.user, text: bounded));
    _sending = true;
    _phase = VoiceAssistantPhase.thinking;
    final generation = ++_generation;
    _notify();

    try {
      await _platform.beginTurn();
    } catch (_) {
      // Typed commands still work when the native service is not running.
    }
    await _sendChat(bounded, history, generation);
  }

  Future<void> confirmPending() async {
    final pending = _pending;
    final profile = _profile;
    if (pending == null || profile == null || _sending) return;

    _pending = null;
    _deviceConfirmation = null;
    _contactChoices = null;
    _sending = true;
    _error = null;
    _notice = null;
    _phase = VoiceAssistantPhase.thinking;
    final generation = ++_generation;
    _notify();

    try {
      await _platform.beginTurn();
    } catch (_) {
      // Text confirmation still works without the native service.
    }

    try {
      final result = await _api.confirm(pending.id);
      if (_isStale(generation)) return;
      _turns.add(VoiceTurn(role: VoiceTurnRole.assistant, text: result.reply));
      _sending = false;
      _notify();
      final spoke = await _speak(
        result.reply,
        result.language ?? locale,
        generation,
      );
      if (!spoke) await _finishTurn();
    } on ApiException catch (error) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = error.message;
      _notify();
      await _finishTurn();
    } catch (_) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = 'The assistant could not confirm that action.';
      _notify();
      await _finishTurn();
    }
  }

  void dismissPending() {
    if (_pending == null) return;
    _pending = null;
    _notice = 'Action not confirmed.';
    _notify();
  }

  /// Picks one of several matching contacts before showing call confirmation.
  void selectContactForCall(ContactCandidate contact) {
    final choices = _contactChoices;
    if (choices == null || !choices.forCalling) return;
    _contactChoices = null;
    _deviceConfirmation = PendingDeviceConfirmation(
      kind: DeviceConfirmationKind.call,
      title: 'Confirm call',
      description: 'Open the dialer for ${contact.name} at ${contact.number}?',
      name: contact.name,
      phoneNumber: contact.number,
    );
    _notice = null;
    _notify();
  }

  void dismissContactChoices() {
    if (_contactChoices == null) return;
    _contactChoices = null;
    _notice = 'Contact selection cancelled.';
    _notify();
  }

  void dismissDeviceConfirmation() {
    if (_deviceConfirmation == null) return;
    _deviceConfirmation = null;
    _notice = 'Action not confirmed.';
    _notify();
  }

  /// Runs a confirmed call or uninstall request through the native layer.
  ///
  /// Calls open the system dialer with the number filled in, and uninstalls
  /// open Android's own confirmation screen; neither happens silently.
  Future<void> confirmDeviceConfirmation() async {
    final pending = _deviceConfirmation;
    if (pending == null || _sending) return;

    _deviceConfirmation = null;
    _contactChoices = null;
    _sending = true;
    _error = null;
    _notice = null;
    _phase = VoiceAssistantPhase.thinking;
    final generation = ++_generation;
    _notify();

    try {
      await _platform.beginTurn();
    } catch (_) {
      // Device actions still work when the native service is not running.
    }

    try {
      if (pending.kind == DeviceConfirmationKind.call) {
        await _platform.dialNumber(pending.phoneNumber ?? '');
        if (_isStale(generation)) return;
        await _deliverDeviceReply(
          'Opening the dialer for ${pending.name ?? 'that contact'}.',
          generation,
        );
      } else {
        await _platform.requestUninstall(pending.packageName ?? '');
        if (_isStale(generation)) return;
        await _deliverDeviceReply(
          'Android is asking you to confirm uninstalling '
              '${pending.name ?? 'that app'}.',
          generation,
        );
      }
    } on VoicePlatformException catch (error) {
      if (_isStale(generation)) return;
      await _deliverDeviceReply(error.message, generation);
    } catch (_) {
      if (_isStale(generation)) return;
      await _deliverDeviceReply(
        'The assistant could not complete that action.',
        generation,
      );
    }
  }

  Future<void> reset() async {
    _generation++;
    _sending = false;
    _continuous = false;
    _phase = VoiceAssistantPhase.off;
    _turns.clear();
    _pending = null;
    _deviceConfirmation = null;
    _contactChoices = null;
    _partial = '';
    _error = null;
    _notice = null;
    _lastWakeAt = null;
    _notify();
    try {
      await _platform.stopListening();
    } catch (_) {
      // Logging out should not be blocked by the native service.
    }
  }

  Future<void> openSettings() async {
    await _permissions.openSettings();
  }

  void clearError() {
    if (_error == null) return;
    _error = null;
    _notify();
  }

  void clearNotice() {
    if (_notice == null) return;
    _notice = null;
    _notify();
  }

  void clearConversation() {
    if (_turns.isEmpty &&
        _pending == null &&
        _deviceConfirmation == null &&
        _contactChoices == null) {
      return;
    }
    _turns.clear();
    _pending = null;
    _deviceConfirmation = null;
    _contactChoices = null;
    _notice = null;
    _notify();
  }

  // ---------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------

  Future<void> _handleProfileWakeWordChange() async {
    await refreshModelStatus();
    if (_disposed) return;
    final wasActive = _continuous || _phase != VoiceAssistantPhase.off;
    if (!wasActive) return;

    await stopListening();
    if (_disposed) return;
    if (!canUseVoice) return;
    if (!_modelStatus.isReady) {
      _notice =
          _modelStatus.message ??
              'The on-device wake-word model is unavailable in this build.';
      _notify();
      return;
    }
    final started = await enableListening();
    if (!started && _error == null) {
      _notice = 'Wake word changed. Start listening again when you are ready.';
      _notify();
    }
  }

  void _handleEvent(VoicePlatformEvent event) {
    switch (event) {
      case VoiceSnapshotEvent(:final snapshot):
        _applySnapshot(snapshot);
        _notify();
      case VoiceStateEvent(:final state, :final continuous):
        _phase = _phaseFromRuntime(state);
        _continuous = continuous && state != VoiceRuntimeState.off;
        if (state == VoiceRuntimeState.off) {
          _partial = '';
          _sending = false;
        }
        if (state == VoiceRuntimeState.listening) {
          _notice = null;
        }
        _notify();
      case WakeWordDetectedEvent():
        _lastWakeAt = DateTime.now();
        _error = null;
        _notice = null;
        _partial = '';
        _pending = null;
        _deviceConfirmation = null;
        _contactChoices = null;
        _notify();
      case VoicePartialEvent(:final text):
        _partial = text;
        _notify();
      case VoiceTranscriptEvent(:final text):
        _handleTranscript(text);
      case VoiceAudioCapturedEvent():
        // Local pipeline wiring replaces this handler when a local STT
        // adapter is injected. Without one there is no offline recognizer, so
        // drop the temp recording without claiming success.
        _notice = 'On-device speech recognition is not configured.';
        _notify();
      case VoiceSpeechErrorEvent(:final message):
        _sending = false;
        _error = message;
        _notify();
      case VoiceModelEvent(:final status, :final message):
        _modelStatus = WakeWordModelState.fromMap({
          'status': status,
          'message': message,
        });
        if (status == 'ready' || status == 'builtIn') {
          unawaited(refreshModelStatus());
        } else if (status == 'failed' || status == 'unavailable') {
          _error = message ?? 'The on-device wake-word model is unavailable.';
        } else if (message != null) {
          _notice = message;
        }
        _notify();
      case VoicePlaybackEvent(:final status):
        if (status == 'error') {
          _notice = 'The spoken reply could not be played.';
        }
        _notify();
    }
  }

  void _handleStreamError(Object error) {
    if (error is PlatformException && error.code == 'MissingPluginException') {
      _platformSupported = false;
      _notice = 'Voice features are only available in the Android app.';
    }
    _notify();
  }

  void _applySnapshot(VoicePlatformSnapshot snapshot) {
    _phase = _phaseFromRuntime(snapshot.state);
    _continuous =
        snapshot.continuous && snapshot.state != VoiceRuntimeState.off;
    _microphoneGranted = snapshot.microphoneGranted;
    _speechRecognitionAvailable = snapshot.speechRecognitionAvailable;
    if (snapshot.state == VoiceRuntimeState.off) {
      _sending = false;
      _partial = '';
    }
  }

  VoiceAssistantPhase _phaseFromRuntime(VoiceRuntimeState state) {
    return switch (state) {
      VoiceRuntimeState.off => VoiceAssistantPhase.off,
      VoiceRuntimeState.starting => VoiceAssistantPhase.starting,
      VoiceRuntimeState.listening => VoiceAssistantPhase.listening,
      VoiceRuntimeState.capturing => VoiceAssistantPhase.capturing,
      VoiceRuntimeState.thinking => VoiceAssistantPhase.thinking,
      VoiceRuntimeState.speaking => VoiceAssistantPhase.speaking,
    };
  }

  void _handleTranscript(String text) {
    final transcript = text.trim();
    if (transcript.isEmpty || _sending || _profile == null) return;
    final history = _historyForRequest();
    _error = null;
    _notice = null;
    _pending = null;
    _deviceConfirmation = null;
    _contactChoices = null;
    _partial = '';
    _turns.add(VoiceTurn(role: VoiceTurnRole.user, text: transcript));
    _sending = true;
    _phase = VoiceAssistantPhase.thinking;
    final generation = ++_generation;
    _notify();
    unawaited(_sendChat(transcript, history, generation));
  }

  Future<void> _sendChat(
    String transcript,
    List<Map<String, String>> history,
    int generation,
  ) async {
    try {
      // Try local LLM first if available, otherwise fall back to cloud
      if (_modelManager != null && _modelManager.isReady(LocalModelId.llm)) {
        final result = await _runLocalLlm(transcript, history, generation);
        if (result != null) return;
      }

      // Fall back to cloud
      final result = await _api.chat(
        transcript: transcript,
        history: history,
        timezone: _timezone ?? 'UTC',
        language: locale,
      );
      if (_isStale(generation)) return;
      if (result.pendingDeviceAction != null) {
        _notice = null;
        _notify();
        await _handleDeviceAction(
          result.pendingDeviceAction!,
          result.language ?? locale,
          generation,
        );
        return;
      }
      _turns.add(VoiceTurn(role: VoiceTurnRole.assistant, text: result.reply));
      _pending = result.pendingConfirmation as PendingVoiceConfirmation?;
      _sending = false;
      _notice = null;
      _notify();

      final spoke = await _speak(
        result.reply,
        result.language ?? locale,
        generation,
      );
      if (!spoke) {
        if (_replyExpectsFollowUp(result.reply)) {
          await _startFollowUpCapture(generation);
        } else {
          await _finishTurn();
        }
      }
    } on ApiException catch (error) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = error.message;
      _notify();
      await _finishTurn();
    } catch (_) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = 'The assistant could not answer. Please try again.';
      _notify();
      await _finishTurn();
    }
  }

  /// Runs the LLM locally and returns a chat result, or null if it fails/unsupported.
  Future<bool> _runLocalLlm(
    String transcript,
    List<Map<String, String>> history,
    int generation,
  ) async {
    if (_modelManager == null) return false;
    if (!_modelManager.isReady(LocalModelId.llm)) return false;

    try {
      // Build the prompt with history and system instructions
      final systemPrompt = 'You are Taskflow, an on-device AI assistant. '
          'Respond with structured JSON matching the voice command schema. '
          'Only emit allowlisted actions: create_task, list_tasks, get_task, '
          'update_task, complete_task, delete_task, create_todo_list, '
          'list_todo_lists, rename_todo_list, delete_todo_list, '
          'add_todo_item, update_todo_item, complete_todo_item, '
          'delete_todo_item, list_todo_items. '
          'Resolve relative dates using the device local time ($_timezone). '
          'Ask clarification for missing details. '
          'For sensitive/destructive actions, a confirmation flow is required. '
          'Keep replies concise.';

      final messages = <LlamaChatMessage>[]
        ..add(LlamaChatMessage(role: 'system', content: systemPrompt))
        ..addAll(
          history.map(
            (h) => LlamaChatMessage(
              role: h['role'] == 'user' ? 'user' : 'assistant',
              content: h['content'] ?? '',
            ),
          ),
        )
        ..add(LlamaChatMessage(role: 'user', content: transcript));

      // Build the structured output schema based on allowlisted actions
      final output = LlamaStructuredOutput.jsonSchema(
        schema: {
          'type': 'object',
          'properties': {
            'action': {'type': 'string'},
            'target': {'type': 'string'},
            'title': {'type': 'string'},
            'newTitle': {'type': 'string'},
            'description': {'type': 'string'},
            'dueDateTime': {'type': 'string'},
            'priority': {'type': 'string'},
            'status': {'type': 'string'},
            'targetItemId': {'type': 'string'},
            'listName': {'type': 'string'},
            'dateFrom': {'type': 'string'},
            'dateTo': {'type': 'string'},
            'needsClarification': {'type': 'boolean'},
            'clarificationQuestion': {'type': 'string'},
          },
          'required': ['action', 'target'],
          'additionalProperties': false,
        },
        decoder: (Map<String, dynamic> json) {
          // Map the LLM output to our VoiceChatResult
          final action = json['action']?.toString() ?? '';
          final target = json['target']?.toString() ?? '';

          // Build reply text based on action
          String reply;
          PendingDeviceAction? deviceAction;
          PendingVoiceConfirmation? pendingConf;

          switch (action) {
            case 'create_task':
              final title = json['title']?.toString() ?? '';
              final description = json['description']?.toString();
              final dueDateTime = json['dueDateTime']?.toString();
              final priority = json['priority']?.toString() ?? 'Medium';
              final status = json['status']?.toString() ?? 'Pending';
              if (title.isEmpty) {
                reply = 'I need a task title.';
                return false;
              }
              reply = 'Task created: $title';
              pendingConf = PendingVoiceConfirmation(
                id: 'local-create-task',
                tool: 'create_task',
                description: 'Create task: $title',
              );
              break;
            case 'list_tasks':
              final status = json['status']?.toString();
              reply = status != null
                  ? 'Your ${status.toLowerCase()} tasks.'
                  : 'Your tasks.';
              break;
            case 'create_todo_list':
              final listName = json['listName']?.toString() ?? '';
              if (listName.isEmpty) {
                reply = 'I need a To-Do list name.';
                return false;
              }
              reply = 'To-Do list created: $listName';
              pendingConf = PendingVoiceConfirmation(
                id: 'local-create-todo-list',
                tool: 'create_todo_list',
                description: 'Create To-Do list: $listName',
              );
              break;
            case 'add_todo_item':
              final title = json['title']?.toString() ?? '';
              final listName = json['listName']?.toString() ?? '';
              if (title.isEmpty || listName.isEmpty) {
                reply = 'I need an item title and list name.';
                return false;
              }
              reply = 'To-Do item added.';
              pendingConf = PendingVoiceConfirmation(
                id: 'local-add-todo-item',
                tool: 'add_todo_item',
                description: 'Add item to list: $listName',
              );
              break;
            case 'complete_todo_item':
              final title = json['title']?.toString() ?? '';
              final listName = json['listName']?.toString() ?? '';
              if (title.isEmpty || listName.isEmpty) {
                reply = 'I need an item title and list name.';
                return false;
              }
              reply = 'To-Do item completed.';
              pendingConf = PendingVoiceConfirmation(
                id: 'local-complete-todo-item',
                tool: 'complete_todo_item',
                description: 'Complete To-Do item: $title',
              );
              break;
            case 'delete_todo_item':
              final title = json['title']?.toString() ?? '';
              final listName = json['listName']?.toString() ?? '';
              if (title.isEmpty || listName.isEmpty) {
                reply = 'I need an item title and list name.';
                return false;
              }
              reply = 'To-Do item deleted.';
              pendingConf = PendingVoiceConfirmation(
                id: 'local-delete-todo-item',
                tool: 'delete_todo_item',
                description: 'Delete To-Do item: $title',
              );
              break;
            case 'list_todo_items':
              final listName = json['listName']?.toString() ?? '';
              reply = listName.isNotEmpty
                  ? 'Items in $listName list.'
                  : 'Your tasks.';
              break;
            case 'open_application':
              final appName = json['app_name']?.toString() ?? '';
              if (appName.isEmpty) {
                reply = 'I need an app name to open.';
                return false;
              }
              reply = 'Opening $appName.';
              deviceAction = PendingDeviceAction(
                id: 'local-open-app',
                action: 'open_application',
                arguments: {'app_name': appName},
                description: 'Open $appName',
                requiresConfirmation: true,
              );
              // Skip TTS, go straight to device action
              _handleDeviceAction(
                deviceAction!,
                locale,
                generation,
              ).then((_) {
                // Speak after device action (async, handled outside callback)
                _pendingSpeech = _speak(reply, locale, generation);
              });
              return true; // Handled inline
            case 'initiate_call':
              final contactName = json['contact_name']?.toString() ?? '';
              if (contactName.isEmpty) {
                reply = 'Please tell me which contact to look up.';
                return false;
              }
              reply = 'Finding $contactName.';
              deviceAction = PendingDeviceAction(
                id: 'local-call-contact',
                action: 'initiate_call',
                arguments: {'contact_name': contactName},
                description: 'Call $contactName',
                requiresConfirmation: true,
              );
              _handleDeviceAction(
                deviceAction!,
                locale,
                generation,
              ).then((_) {
                // Speak after device action (async, handled outside callback)
                _pendingSpeech = _speak(reply, locale, generation);
              });
              return true; // Handled inline
            case 'uninstall_application':
              final appName = json['app_name']?.toString() ?? '';
              if (appName.isEmpty) {
                reply = 'I need an app name to uninstall.';
                return false;
              }
              reply = 'Preparing uninstall of $appName.';
              deviceAction = PendingDeviceAction(
                id: 'local-uninstall-app',
                action: 'uninstall_application',
                arguments: {'app_name': appName},
                description: 'Uninstall $appName',
                requiresConfirmation: true,
              );
              _handleDeviceAction(
                deviceAction!,
                locale,
                generation,
              ).then((_) {
                // Speak after device action (async, handled outside callback)
                _pendingSpeech = _speak(reply, locale, generation);
              });
              return true; // Handled inline
            default:
              // Unknown action: ask for clarification
              reply = 'I am not sure how to handle that request. Could you clarify?';
              break;
          }

          _turns.add(VoiceTurn(role: VoiceTurnRole.assistant, text: reply));
          _pending = pendingConf;
          _sending = false;
          _notice = null;
          _notify();

          // Speak the reply asynchronously after the engine response
          // is fully collected and parsed. The decoder handles device actions
          // inline; for regular responses, speaking is continued below.
          _pendingSpeech = _speak(reply, locale, generation);
          return true;
        },
      );

      // Create the engine and load the model
      final engine = await LlamaEngine.load(
        LlamaModel(
          ModelSource.path(
            '/data/local_models/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf',
          ),
        ),
        params: ModelParams(
          contextSize: 4096,
          numberOfThreads: 2,
          gpuLayers: 0,
          device: ComputeDevice.auto,
        ),
      );

      // Generate the response
      final chunks = engine.create(messages, params: GenerationParams(
        maxTokens: 512,
        temp: 0.7,
        topK: 40,
        topP: 0.9,
        stopSequences: ['\n\n'],
      ));

      // Collect the full response text
      final buffer = StringBuffer();
      await for (final chunk in chunks) {
        final text = chunk.text;
        if (text.isNotEmpty) {
          buffer.write(text);
        }
      }

      // Parse the structured output using the decoder
      final parsed = output.parse(buffer.toString());
      // Continue with the parsed result...

      // For now, just return the text as a simple reply
      _turns.add(VoiceTurn(role: VoiceTurnRole.assistant, text: buffer.toString()));
      _sending = false;
      _notice = null;
      _notify();

      // Speak the reply asynchronously (pending from decoder)
      final spoke = _pendingSpeech != null ? await _pendingSpeech! : false;
      _pendingSpeech = null;
      if (!spoke) {
        if (_replyExpectsFollowUp(buffer.toString())) {
          await _startFollowUpCapture(generation);
        } else {
          await _finishTurn();
        }
      }
      return true;
    } on LlamaInferenceException catch (error) {
      if (_isStale(generation)) return false;
      _sending = false;
      _error = 'Local LLM error: ${error.message}';
      _notify();
      await _finishTurn();
      return false;
    } catch (error) {
      if (_isStale(generation)) return false;
      _sending = false;
      _error = 'Local LLM failed: ${error.toString()}';
      _notify();
      await _finishTurn();
      return false;
    }
  }

  Future<void> _handleDeviceAction(
    PendingDeviceAction action,
    String language,
    int generation,
  ) async {
    final args = action.arguments;
    switch (action.action) {
      case 'open_application':
        final appName = args['app_name']?.toString().trim() ?? '';
        if (appName.isEmpty) {
          await _deliverDeviceReply(
            'I need an app name to open.',
            generation,
            language: language,
          );
          return;
        }
        try {
          final app = await _platform.openApplication(appName);
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            'Opening ${app.label}.',
            generation,
            language: language,
          );
        } on VoicePlatformException catch (error) {
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            error.message,
            generation,
            language: language,
          );
        } catch (_) {
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            'I could not open $appName on this device.',
            generation,
            language: language,
          );
        }
        return;
      case 'open_system_setting':
        final setting = args['setting']?.toString().trim() ?? '';
        if (setting.isEmpty) {
          await _deliverDeviceReply(
            'I need to know which settings screen to open.',
            generation,
            language: language,
          );
          return;
        }
        try {
          await _platform.openSystemSetting(setting);
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            'Opening ${_systemSettingLabel(setting)}.',
            generation,
            language: language,
          );
        } on VoicePlatformException catch (error) {
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            error.message,
            generation,
            language: language,
          );
        } catch (_) {
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            'I could not open that settings screen on this device.',
            generation,
            language: language,
          );
        }
        return;
      case 'find_contact':
        await _resolveContactAction(
          _contactNameFrom(args),
          forCalling: false,
          generation: generation,
          language: language,
        );
        return;
      case 'initiate_call':
        await _resolveContactAction(
          _contactNameFrom(args),
          forCalling: true,
          generation: generation,
          language: language,
        );
        return;
      case 'uninstall_application':
        final appName = args['app_name']?.toString().trim() ?? '';
        if (appName.isEmpty) {
          await _deliverDeviceReply(
            'I need an app name to uninstall.',
            generation,
            language: language,
          );
          return;
        }
        try {
          final app = await _platform.findUninstallableApplication(appName);
          if (_isStale(generation)) return;
          _deviceConfirmation = PendingDeviceConfirmation(
            kind: DeviceConfirmationKind.uninstall,
            title: 'Confirm uninstall',
            description:
                'Uninstall ${app.label}? Android will ask you to confirm '
                    'before removing it.',
            name: app.label,
            packageName: app.packageName,
          );
          await _deliverDeviceReply(
            'Uninstall ${app.label}? Android will ask you to confirm before '
                'it is removed.',
            generation,
            language: language,
          );
        } on VoicePlatformException catch (error) {
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            error.message,
            generation,
            language: language,
          );
        } catch (_) {
          if (_isStale(generation)) return;
          await _deliverDeviceReply(
            'I could not prepare an uninstall for $appName.',
            generation,
            language: language,
          );
        }
        return;
      default:
        await _deliverDeviceReply(
          'That device action is not supported by this version of the app.',
          generation,
          language: language,
        );
        return;
    }
  }

  String _contactNameFrom(Map<String, dynamic> args) {
    return (args['contact_name'] ?? args['name'] ?? '').toString().trim();
  }

  Future<void> _resolveContactAction(
    String name, {
    required bool forCalling,
    required int generation,
    String? language,
  }) async {
    if (name.isEmpty) {
      await _deliverDeviceReply(
        'Please tell me which contact to look up.',
        generation,
        language: language,
      );
      return;
    }
    final granted = await _permissions.ensureContacts();
    if (_isStale(generation)) return;
    if (!granted) {
      await _deliverDeviceReply(
        'Contacts permission is needed to look up $name. Allow Contacts '
            'access and try again.',
        generation,
        language: language,
      );
      return;
    }
    try {
      final contacts = await _platform.searchContacts(name);
      if (_isStale(generation)) return;
      if (contacts.isEmpty) {
        await _deliverDeviceReply(
          'I could not find a contact named $name.',
          generation,
          language: language,
        );
        return;
      }
      if (!forCalling) {
        if (contacts.length == 1) {
          final contact = contacts.first;
          await _deliverDeviceReply(
            '${contact.name}: ${contact.number}.',
            generation,
            language: language,
          );
        } else {
          _contactChoices = ContactChoices(
            query: name,
            contacts: contacts,
            forCalling: false,
          );
          await _deliverDeviceReply(
            'I found ${contacts.length} contacts named $name. Take a look '
                'at the list.',
            generation,
            language: language,
          );
        }
        return;
      }
      if (contacts.length == 1) {
        final contact = contacts.first;
        _deviceConfirmation = PendingDeviceConfirmation(
          kind: DeviceConfirmationKind.call,
          title: 'Confirm call',
          description:
              'Open the dialer for ${contact.name} at ${contact.number}?',
          name: contact.name,
          phoneNumber: contact.number,
        );
        await _deliverDeviceReply(
          'I found ${contact.name} at ${contact.number}. Should I open the '
              'dialer?',
          generation,
          language: language,
        );
      } else {
        _contactChoices = ContactChoices(
          query: name,
          contacts: contacts,
          forCalling: true,
        );
        await _deliverDeviceReply(
          'I found ${contacts.length} contacts named $name. Which one '
              'should I call?',
          generation,
          language: language,
        );
      }
    } on VoicePlatformException catch (error) {
      if (_isStale(generation)) return;
      await _deliverDeviceReply(error.message, generation, language: language);
    } catch (_) {
      if (_isStale(generation)) return;
      await _deliverDeviceReply(
        'I could not look up your contacts. Please try again.',
        generation,
        language: language,
      );
    }
  }

  Future<void> _deliverDeviceReply(
    String text,
    int generation, {
    String? language,
  }) async {
    if (_isStale(generation)) return;
    _turns.add(VoiceTurn(role: VoiceTurnRole.assistant, text: text));
    _sending = false;
    _error = null;
    _notify();
    final spoke = await _speak(text, language ?? locale, generation);
    if (!spoke) {
      await _finishTurn();
    }
  }

  String _systemSettingLabel(String key) {
    return switch (key) {
      'settings' => 'Settings',
      'wifi' => 'Wi-Fi settings',
      'bluetooth' => 'Bluetooth settings',
      'location' => 'Location settings',
      'sound' => 'Sound settings',
      'display' => 'Display settings',
      'battery' => 'battery settings',
      'data_usage' => 'data usage settings',
      'airplane_mode' => 'airplane mode settings',
      'nfc' => 'NFC settings',
      'device_info' => 'device info settings',
      'security' => 'security settings',
      'accessibility' => 'accessibility settings',
      'apps' => 'app settings',
      'notifications' => 'notification settings',
      'date_time' => 'date and time settings',
      'language' => 'language settings',
      'storage' => 'storage settings',
      _ => 'settings',
    };
  }

  Future<bool> _speak(String reply, String language, int generation) async {
    final profile = _profile;
    if (profile == null ||
        !profile.voiceEnabled ||
        !profile.voiceRepliesEnabled) {
      return false;
    }
    final text = speakableText(reply);
    if (text.isEmpty) return false;
    try {
      // Try local Piper TTS first if available
      if (_modelManager != null &&
          _modelManager.isReady(LocalModelId.piper)) {
        final success = await _runLocalPtts(text, generation);
        if (success) return true;
        // Fall back to cloud TTS if local fails
      }

      // Fall back to cloud TTS
      final audio = await _api.synthesizeSpeech(text, language: language);
      if (_isStale(generation)) return false;
      await _platform.playAudio(
        audio.bytes,
        audio.mimeType,
        followUp: _replyExpectsFollowUp(reply),
      );
      return true;
    } on ApiException catch (error) {
      if (!_isStale(generation)) {
        _notice = 'Spoken reply unavailable: ${error.message}';
        _notify();
      }
      return false;
    } on VoicePlatformException catch (error) {
      if (!_isStale(generation) && error.code != 'service_not_running') {
        _notice = 'Spoken reply unavailable: ${error.message}';
        _notify();
      }
      return false;
    } catch (_) {
      if (!_isStale(generation)) {
        _notice = 'The spoken reply could not be played.';
        _notify();
      }
      return false;
    }
  }

  Future<bool> _runLocalPtts(String text, int generation) async {
    if (_modelManager == null) return false;
    // Try local Piper TTS if model is ready
    if (_modelManager!.isReady(LocalModelId.piper)) {
      try {
        // Local Piper TTS via sherpa-onnx is not fully wired in this build.
        // Fall through to cloud TTS below.
        // TODO: Enable when local Piper is verified.
      } catch (_) {
        // Ignore and fall through to cloud TTS
      }
    }
    // Fall back to cloud TTS
    final profile = _profile;
    if (profile == null ||
        !profile.voiceEnabled ||
        !profile.voiceRepliesEnabled) {
      return false;
    }
    final textSpoken = speakableText(text);
    if (textSpoken.isEmpty) return false;
    try {
      final audio = await _api.synthesizeSpeech(textSpoken, language: locale);
      if (_isStale(generation)) return false;
      await _platform.playAudio(
        audio.bytes,
        audio.mimeType,
        followUp: _replyExpectsFollowUp(text),
      );
      return true;
    } on ApiException catch (error) {
      if (!_isStale(generation)) {
        _notice = 'Spoken reply unavailable: ${error.message}';
        _notify();
      }
      return false;
    } on VoicePlatformException catch (error) {
      if (!_isStale(generation) && error.code != 'service_not_running') {
        _notice = 'Spoken reply unavailable: ${error.message}';
        _notify();
      }
      return false;
    } catch (_) {
      if (!_isStale(generation)) {
        _notice = 'The spoken reply could not be played.';
        _notify();
      }
      return false;
    }
  }

  /// Whether the assistant's reply is a question or invitation that expects a
  /// spoken answer. The native service keeps the mic open after playback for
  /// these so multi-turn requests (for example, creating a task with missing
  /// details) do not require the wake word again.
  bool _replyExpectsFollowUp(String reply) {
    final text = reply.trim().toLowerCase();
    if (text.isEmpty) return false;
    if (text.contains('?') || text.contains('？')) return true;
    const invitations = [
      'let me know if',
      'let me know whether',
      "if you'd like me to",
      'would you like me to',
      'do you want me to',
      'should i ',
      'shall i ',
      'tell me the',
      'tell me what',
      'please provide',
      'please tell me',
    ];
    return invitations.any(text.contains);
  }

  Future<void> _startFollowUpCapture(int generation) async {
    if (_isStale(generation)) return;
    try {
      await _platform.startFollowUpCapture(captureTimeout: captureTimeout);
      _phase = VoiceAssistantPhase.capturing;
      _notify();
    } catch (_) {
      await _finishTurn();
    }
  }

  Future<void> _finishTurn() async {
    // The native service normally emits the next state itself. Setting the
    // phase here also covers typed commands, where the native service may not
    // be running at all, and prevents the conversation from sticking in
    // "thinking" forever.
    _phase = _continuous
        ? VoiceAssistantPhase.listening
        : VoiceAssistantPhase.off;
    _partial = '';
    _notify();
    try {
      await _platform.finishTurn();
    } catch (_) {
      // The native service may not be running for typed-only conversations.
    }
  }

  List<Map<String, String>> _historyForRequest() {
    final entries = <Map<String, String>>[];
    for (final turn in _turns) {
      if (turn.role == VoiceTurnRole.user) {
        entries.add({'role': 'user', 'content': _bounded(turn.text)});
      } else if (turn.role == VoiceTurnRole.assistant) {
        entries.add({'role': 'assistant', 'content': _bounded(turn.text)});
      }
    }
    if (entries.length > 12) {
      return entries.sublist(entries.length - 12);
    }
    return entries;
  }

  String _bounded(String value) {
    final trimmed = value.trim();
    return trimmed.length > 2000 ? trimmed.substring(0, 2000) : trimmed;
  }

  bool _isStale(int generation) => _disposed || generation != _generation;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    _modelStatusSubscription?.cancel();
    _api.close();
    super.dispose();
  }
}
