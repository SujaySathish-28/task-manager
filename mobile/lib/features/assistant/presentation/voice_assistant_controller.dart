import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/config/app_config.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/models/assistant_profile.dart';
import '../../../core/utils/timezone_service.dart';
import '../../../core/utils/wake_word_profiles.dart';
import '../data/contact_matcher.dart';
import '../data/local_inference_exception.dart';
import '../data/local_intent_fast_path.dart';
import '../data/local_llm.dart';
import '../data/local_model_manifest.dart';
import '../data/local_model_manager.dart';
import '../data/local_speech_recognizer.dart';
import '../data/local_tts.dart';
import '../data/speech_transcript_cleaner.dart';
import '../data/voice_api.dart';
import '../data/voice_platform.dart';
import '../../../core/offline/offline_sync_service.dart';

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
       _pipelineState = initialPipelineState ?? LocalPipelineState.idle,
       _timezoneService = timezoneService ?? DeviceTimezoneService() {
    _subscription = _platform.events.listen(
      _handleEvent,
      onError: _handleStreamError,
    );
    final manager = _modelManager;
    if (manager != null) {
      manager.addListener(_handleModelManagerChanged);
      for (final spec in manager.specs) {
        _lastModelStates[spec.id] = manager.stateFor(spec.id);
      }
      unawaited(manager.initialize());
    }
  }

  final VoicePlatform _platform;
  final VoiceApi _api;
  final VoicePermissions _permissions;
  final LocalModelManager? _modelManager;
  final TimezoneService _timezoneService;
  final Duration captureTimeout;
  VoiceAssistantPhase _phase = VoiceAssistantPhase.off;
  LocalPipelineState _pipelineState;

  final StreamController<LocalPipelineState> _pipelineStateController =
      StreamController<LocalPipelineState>.broadcast();
  final StreamController<LocalModelState> _modelStatusController =
      StreamController<LocalModelState>.broadcast();
  final Map<LocalModelId, LocalModelState> _lastModelStates = {};
  LocalLlmService? _localLlm;
  LocalSpeechRecognizer? _localSpeech;
  LocalTts? _localTts;
  final Map<String, Uint8List> _ttsCache = <String, Uint8List>{};
  final Map<String, Future<Uint8List>> _ttsInFlight =
      <String, Future<Uint8List>>{};
  final Set<String> _processedCaptureIds = <String>{};
  List<ContactCandidate>? _allContactsCache;
  DateTime? _allContactsFetchedAt;
  String? _lastAudioTranscript;
  DateTime? _lastAudioTranscriptAt;

  Stream<LocalPipelineState> get pipelineStateChanges =>
      _pipelineStateController.stream;

  Stream<LocalModelState> get modelStatusChanges =>
      _modelStatusController.stream;

  LocalPipelineState get pipelineState => _pipelineState;

  LocalModelManager? get modelManager => _modelManager;

  LocalModelState? modelState(LocalModelId id) => _modelManager?.stateFor(id);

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

  Future<bool> downloadModel(LocalModelId id) async {
    final manager = _modelManager;
    if (manager == null) return false;
    final ok = await manager.downloadModel(id);
    if (!ok) {
      final state = manager.stateFor(id);
      _notice = state.message ?? 'Could not download the model.';
      _notify();
    }
    return ok;
  }

  Future<void> downloadAllModels() async {
    final manager = _modelManager;
    if (manager == null) return;
    try {
      await manager.ensureAllReady();
    } on LocalModelException catch (error) {
      _notice = error.message;
      _notify();
    } catch (_) {
      _notice = 'Could not download the on-device models.';
      _notify();
    }
  }

  void _handleModelManagerChanged() {
    if (_disposed) return;
    final manager = _modelManager;
    if (manager != null) {
      for (final spec in manager.specs) {
        final state = manager.stateFor(spec.id);
        final previous = _lastModelStates[spec.id];
        if (previous == null || !_sameModelState(previous, state)) {
          _lastModelStates[spec.id] = state;
          if (!_modelStatusController.isClosed) {
            _modelStatusController.add(state);
          }
        }
      }
    }
    _notify();
  }

  bool _sameModelState(LocalModelState a, LocalModelState b) {
    return a.id == b.id &&
        a.status == b.status &&
        a.progress == b.progress &&
        a.receivedBytes == b.receivedBytes &&
        a.totalBytes == b.totalBytes &&
        a.message == b.message &&
        a.errorCode == b.errorCode;
  }

  void _setPipelineState(LocalPipelineState next) {
    if (_pipelineState == next) return;
    _pipelineState = next;
    if (!_pipelineStateController.isClosed) {
      _pipelineStateController.add(next);
    }
    _notify();
  }

  Future<void> _setNativeStage(LocalPipelineState next) async {
    final platform = _platform;
    if (platform is! LocalVoicePlatformControls) return;
    try {
      await (platform as LocalVoicePlatformControls).setStage(
        localPipelineStateName(next),
      );
    } catch (_) {
      // Native state events remain authoritative.
    }
  }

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
    if (_modelManager != null) {
      await _modelManager.initialize();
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
      if (_modelManager != null) {
        await _modelManager.initialize();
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
      unawaited(_prewarmLocalPipeline());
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
      unawaited(_prewarmLocalPipeline());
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
      description: 'Call ${contact.name} at ${contact.number}?',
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
  /// Calls request the phone permission and place the call through the system
  /// dialer (falling back to a pre-filled dialer if permission is denied).
  /// Uninstalls open Android's own confirmation screen; neither happens
  /// silently.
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
        final canCall = await _permissions.ensurePhoneCall();
        if (_isStale(generation)) return;
        await _platform.dialNumber(pending.phoneNumber ?? '');
        if (_isStale(generation)) return;
        final name = pending.name ?? 'that contact';
        await _deliverDeviceReply(
          canCall
              ? 'Calling $name.'
              : 'Opening the dialer for $name. Allow phone permission to '
                    'place calls directly.',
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
    _allContactsCache = null;
    _allContactsFetchedAt = null;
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
      case VoiceStateEvent(
        :final state,
        :final continuous,
        :final pipelineState,
      ):
        _phase = _phaseFromRuntime(state);
        _continuous = continuous && state != VoiceRuntimeState.off;
        if (state == VoiceRuntimeState.off) {
          _partial = '';
          _sending = false;
        }
        if (state == VoiceRuntimeState.listening) {
          _notice = null;
        }
        _setPipelineState(
          pipelineState ?? pipelineStateFromRuntime(state),
        );
        _notify();
      case WakeWordDetectedEvent():
        _lastWakeAt = DateTime.now();
        _error = null;
        _notice = null;
        _partial = '';
        _pending = null;
        _deviceConfirmation = null;
        _contactChoices = null;
        _setPipelineState(LocalPipelineState.wakeWordDetected);
        final profile = _profile;
        unawaited(_prewarmLocalPipeline());
        if (_modelManager != null &&
            profile != null &&
            profile.voiceEnabled &&
            profile.voiceRepliesEnabled) {
          unawaited(_speakWakeGreeting(_generation));
        }
        _notify();
      case VoicePartialEvent(:final text):
        _partial = text;
        _notify();
      case VoiceTranscriptEvent(:final text):
        _handleTranscript(text);
      case final VoiceAudioCapturedEvent captured:
        if (_modelManager == null) {
          _notice = 'On-device speech recognition is not configured.';
          _notify();
        } else {
          unawaited(_handleLocalAudioCaptured(captured));
        }
      case VoiceSpeechErrorEvent(:final message):
        _sending = false;
        _error = message;
        _setPipelineState(LocalPipelineState.error);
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
          _notify();
        }
    }
  }

  Future<void> _speakWakeGreeting(int generation) async {
    final manager = _modelManager;
    if (_disposed || manager == null || _profile == null) return;
    final profile = _profile!;
    if (!profile.voiceEnabled || !profile.voiceRepliesEnabled) return;
    // Only greet from already-installed weights. Downloading the voice on the
    // wake word would delay the mic; the native 4s fallback opens it instead.
    if (!manager.isReady(LocalModelId.piper)) return;
    try {
      await _speak('How can I help?', locale, generation);
    } catch (_) {
      // The native service falls back to opening the microphone on its own.
    }
  }

  /// Loads already-installed local models and the short wake greeting in the
  /// background so the first command does not pay model-load latency.
  Future<void> _prewarmLocalPipeline() async {
    final manager = _modelManager;
    final profile = _profile;
    if (_disposed || manager == null || profile == null) return;
    if (!profile.voiceEnabled) return;

    if (manager.isReady(LocalModelId.whisper)) {
      final speech = _localSpeech ??= LocalSpeechRecognizer();
      unawaited(
        speech.warmUp(
          encoderPath: manager.filePath(
            LocalModelId.whisper,
            whisperEncoderRelative,
          ),
          decoderPath: manager.filePath(
            LocalModelId.whisper,
            whisperDecoderRelative,
          ),
          tokensPath: manager.filePath(
            LocalModelId.whisper,
            whisperTokensRelative,
          ),
          language: locale.startsWith('en') ? 'en' : locale,
        ),
      );
    }
    if (profile.voiceRepliesEnabled && manager.isReady(LocalModelId.piper)) {
      final tts = _localTts ??= LocalTts();
      unawaited(
        tts.warmUp(
          modelPath: manager.filePath(
            LocalModelId.piper,
            piperModelRelative,
          ),
          lexiconPath: manager.filePath(
            LocalModelId.piper,
            lexiconFileName,
          ),
          tokensPath: manager.filePath(
            LocalModelId.piper,
            piperTokensRelative,
          ),
        ),
      );
      unawaited(_prewarmGreeting());
    }
    if (manager.isReady(LocalModelId.llm)) {
      final llm = _localLlm ??= LocalLlmService();
      unawaited(
        llm.warmUp(
          modelPath: manager.filePath(LocalModelId.llm, llmModelFileName),
        ),
      );
    }
    if (!manager.isReady(LocalModelId.vad) &&
        manager.specs.any((spec) => spec.id == LocalModelId.vad)) {
      // Tiny VAD model: fetch it in the background on first use so native
      // endpointing can switch from the energy fallback to Silero.
      unawaited(manager.ensureReady(LocalModelId.vad).catchError((_) {}));
    }
  }

  Future<void> _prewarmGreeting() async {
    if (_disposed) return;
    try {
      await _synthesizeLocalTts('How can I help?');
    } catch (_) {
      // Best effort; the greeting falls back when actually requested.
    }
  }

  Future<void> _handleLocalAudioCaptured(
    VoiceAudioCapturedEvent event,
  ) async {
    final manager = _modelManager;
    final path = event.path;
    if (manager == null) return;
    final captureId = event.captureId.trim();
    if (captureId.isNotEmpty) {
      if (_processedCaptureIds.contains(captureId)) {
        unawaited(_deleteTemporaryAudio(path));
        return;
      }
      _processedCaptureIds.add(captureId);
      if (_processedCaptureIds.length > 64) {
        _processedCaptureIds.remove(_processedCaptureIds.first);
      }
    }
    // Native sends the state transition to transcribing before emitting
    // audioCaptured, so `_phase` may already be `thinking` here. Only skip if
    // another turn is actively being processed (e.g. a typed command).
    if (_sending || _phase == VoiceAssistantPhase.speaking) {
      unawaited(_deleteTemporaryAudio(path));
      return;
    }
    final generation = ++_generation;
    _sending = true;
    _error = null;
    _notice = null;
    _partial = '';
    _phase = VoiceAssistantPhase.thinking;
    _setPipelineState(LocalPipelineState.transcribing);
    unawaited(_setNativeStage(LocalPipelineState.transcribing));
    _notify();

    try {
      if (path.isEmpty) {
        throw const LocalInferenceException(
          'stt_missing_audio',
          'The recording was not saved. Please try again.',
        );
      }
      try {
        await manager.ensureReady(LocalModelId.whisper);
      } on LocalModelException catch (error) {
        throw LocalInferenceException(error.code, error.message);
      } catch (_) {
        throw const LocalInferenceException(
          'stt_model_unavailable',
          'The on-device speech model could not be prepared. '
              'Download it from the Assistant screen and try again.',
        );
      }
      if (_isStale(generation)) return;

      final speech = _localSpeech ??= LocalSpeechRecognizer();
      final transcript = await speech.transcribeWavFile(
        wavPath: path,
        encoderPath: manager.filePath(
          LocalModelId.whisper,
          whisperEncoderRelative,
        ),
        decoderPath: manager.filePath(
          LocalModelId.whisper,
          whisperDecoderRelative,
        ),
        tokensPath: manager.filePath(
          LocalModelId.whisper,
          whisperTokensRelative,
        ),
        language: locale.startsWith('en') ? 'en' : locale,
      );
      if (_isStale(generation)) return;

      final trimmed = cleanSpeechTranscript(transcript);
      if (trimmed.isEmpty) {
        _sending = false;
        _notice = "I didn't catch that. Please try again.";
        _notify();
        await _finishTurn();
        return;
      }
      final now = DateTime.now();
      if (captureId.isEmpty &&
          trimmed == _lastAudioTranscript &&
          _lastAudioTranscriptAt != null &&
          now.difference(_lastAudioTranscriptAt!) <
              const Duration(milliseconds: 1500)) {
        _sending = false;
        await _finishTurn();
        return;
      }
      _lastAudioTranscript = trimmed;
      _lastAudioTranscriptAt = now;
      if (_profile == null) {
        _sending = false;
        await _finishTurn();
        return;
      }

      final history = _historyForRequest();
      _pending = null;
      _deviceConfirmation = null;
      _contactChoices = null;
      _turns.add(VoiceTurn(role: VoiceTurnRole.user, text: trimmed));
      _phase = VoiceAssistantPhase.thinking;
      _setPipelineState(LocalPipelineState.thinking);
      unawaited(_setNativeStage(LocalPipelineState.thinking));
      _notify();
      await _sendChat(trimmed, history, generation);
    } on LocalInferenceException catch (error) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = error.message;
      _setPipelineState(LocalPipelineState.error);
      _notify();
      await _finishTurn();
    } catch (_) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = 'On-device speech recognition failed. Please try again.';
      _setPipelineState(LocalPipelineState.error);
      _notify();
      await _finishTurn();
    } finally {
      unawaited(_deleteTemporaryAudio(path));
    }
  }

  Future<void> _deleteTemporaryAudio(String path) async {
    if (path.isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Temporary recordings are cleaned up best effort.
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
    _setPipelineState(snapshot.effectivePipelineState);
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
    final transcript = cleanSpeechTranscript(text);
    if (transcript.isEmpty ||
        _sending ||
        _phase == VoiceAssistantPhase.thinking ||
        _phase == VoiceAssistantPhase.speaking ||
        _profile == null) {
      return;
    }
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
    _setPipelineState(LocalPipelineState.thinking);
    _notify();
    unawaited(_sendChat(transcript, history, generation));
  }

  Future<void> _sendChat(
    String transcript,
    List<Map<String, String>> history,
    int generation,
  ) async {
    if (_modelManager != null) {
      await _runLocalLlm(transcript, history, generation);
      return;
    }

    // Legacy/cloud path used when no on-device model manager is configured.
    try {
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
      _pending = result.pendingConfirmation;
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

  /// Runs the fully on-device assistant pipeline. Never falls back to cloud.
  Future<void> _runLocalLlm(
    String transcript,
    List<Map<String, String>> history,
    int generation,
  ) async {
    final manager = _modelManager;
    if (manager == null) return;
    _phase = VoiceAssistantPhase.thinking;
    _setPipelineState(LocalPipelineState.thinking);
    unawaited(_setNativeStage(LocalPipelineState.thinking));
    _notify();

    final fastResponse = fastLocalIntent(transcript);
    if (fastResponse != null && fastResponse.action != null) {
      final action = PendingDeviceAction(
        id: 'local-${fastResponse.action}',
        action: fastResponse.action!,
        arguments: fastResponse.arguments,
        description: fastResponse.reply.isEmpty
            ? fastResponse.action!
            : fastResponse.reply,
        requiresConfirmation: true,
      );
      _setPipelineState(LocalPipelineState.executingAction);
      unawaited(_setNativeStage(LocalPipelineState.executingAction));
      _notify();
      await _handleDeviceAction(action, locale, generation);
      return;
    }

    try {
      try {
        await manager.ensureReady(LocalModelId.llm);
      } on LocalModelException catch (error) {
        throw LocalInferenceException(error.code, error.message);
      } catch (_) {
        throw const LocalInferenceException(
          'llm_model_unavailable',
          'The on-device language model could not be prepared. '
              'Download it from the Assistant screen and try again.',
        );
      }
      if (_isStale(generation)) return;

      final service = _localLlm ??= LocalLlmService();
      final rawResponse = await service.generate(
        modelPath: manager.filePath(LocalModelId.llm, llmModelFileName),
        systemPrompt: _localSystemPrompt(DateTime.now()),
        history: history,
        userText: transcript,
      );
      if (_isStale(generation)) return;
      final response = _applyTranscriptIntent(transcript, rawResponse);

      if (response.action != null) {
        final action = PendingDeviceAction(
          id: 'local-${response.action}',
          action: response.action!,
          arguments: response.arguments,
          description: response.reply.isEmpty
              ? response.action!
              : response.reply,
          requiresConfirmation: true,
        );
        _setPipelineState(LocalPipelineState.executingAction);
        unawaited(_setNativeStage(LocalPipelineState.executingAction));
        _notify();
        await _handleDeviceAction(action, locale, generation);
        return;
      }

      final reply = response.reply.trim().isEmpty
          ? 'Sorry, I did not understand that.'
          : response.reply.trim();
      _turns.add(VoiceTurn(role: VoiceTurnRole.assistant, text: reply));
      _pending = null;
      _sending = false;
      _error = null;
      _notice = null;
      _notify();

      final spoke = await _speak(reply, locale, generation);
      if (_isStale(generation)) return;
      if (!spoke) {
        if (_replyExpectsFollowUp(reply)) {
          await _startFollowUpCapture(generation);
        } else {
          await _finishTurn();
        }
      }
    } on LocalInferenceException catch (error) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = error.message;
      _setPipelineState(LocalPipelineState.error);
      _notify();
      await _finishTurn();
    } catch (_) {
      if (_isStale(generation)) return;
      _sending = false;
      _error = 'The on-device assistant could not answer. Please try again.';
      _setPipelineState(LocalPipelineState.error);
      _notify();
      await _finishTurn();
    }
  }

  /// Corrects a small model's misrouting for explicit call requests.
  ///
  /// The GGUF model sometimes chooses `open_application` with app_name "Phone"
  /// (which can fuzzy-match an unrelated app such as PhonePe) or drops the
  /// action entirely even though the transcript clearly says "call <name>".
  LocalLlmResponse _applyTranscriptIntent(
    String transcript,
    LocalLlmResponse response,
  ) {
    final callTarget = _callTargetFromTranscript(transcript);
    if (callTarget == null) return response;
    final existing =
        (response.arguments['contact_name'] ?? '').toString().trim();
    if (response.action == 'initiate_call' && existing.isNotEmpty) {
      return response;
    }
    final contactName = existing.isNotEmpty ? existing : callTarget;
    return LocalLlmResponse(
      reply: 'Calling $contactName.',
      action: 'initiate_call',
      arguments: {'contact_name': contactName},
    );
  }

  String? _callTargetFromTranscript(String transcript) {
    final match = RegExp(
      r'^(?:(?:hey|ok|okay)\s+\w+[,\s]+)?'
      r'(?:(?:please|can you|could you|would you)\s+)*'
      r'(?:call|dial|ring|phone)\s+(?:up\s+)?(.+)$',
      caseSensitive: false,
    ).firstMatch(transcript.trim());
    if (match == null) return null;
    var name = match
        .group(1)!
        .trim()
        .replaceFirst(RegExp(r'\s+(?:please|now)$', caseSensitive: false), '')
        .trim();
    name = name.replaceAll(RegExp(r'''^[\s"'.,!?]+|[\s"'.,!?]+$'''), '');
    return name.isEmpty ? null : name;
  }

  String _localSystemPrompt(DateTime now) {
    final timezone = _timezone ?? 'UTC';
    final date =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final time =
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}';
    return 'You are Taskflow, a concise on-device voice assistant. '
        'Current local date: $date, time: $time ($timezone). '
        'Return only one JSON object with keys reply, action, app_name, '
        'setting, contact_name. Empty string for unused keys. '
        'Allowed action values: none, open_application, open_system_setting, '
        'find_contact, initiate_call, uninstall_application.\n'
        'Rules:\n'
        '- To open or launch ANY app (YouTube, WhatsApp, Chrome, Camera, '
        'Phone), use action="open_application", put the app name in app_name, '
        'and leave setting empty. Never use open_system_setting for apps.\n'
        '- To change/open a phone setting (Wi-Fi, Bluetooth, display, sound, '
        'battery, etc.), use action="open_system_setting" and set setting to '
        'one of: settings, wifi, bluetooth, location, sound, display, '
        'battery, data_usage, airplane_mode, nfc, device_info, security, '
        'accessibility, apps, notifications, date_time, language, storage.\n'
        '- When the user says call/dial/ring someone, ALWAYS use '
        'action="initiate_call", put the person name in contact_name, and '
        'leave app_name and setting empty. Never use open_application for a '
        'call, and never put Phone, PhonePe, or any app name in app_name for '
        'a call. To look up someone without calling, use '
        'action="find_contact".\n'
        '- Creating tasks, reminders, alarms, to-do lists, sending messages, '
        'and editing data is unavailable offline. Never claim you set an '
        'alarm, created a task or reminder, or changed anything. If asked, '
        'say you can only open apps, open settings, and help with contacts '
        'and calls offline.\n'
        '- For normal conversation, set action="none". Keep reply under 25 '
        'words.\n'
        'Examples:\n'
        'User: Open YouTube\n'
        'Assistant: {"reply":"Opening YouTube.","action":"open_application","app_name":"YouTube","setting":"","contact_name":""}\n'
        'User: Call Steven\n'
        'Assistant: {"reply":"Calling Steven.","action":"initiate_call","app_name":"","setting":"","contact_name":"Steven"}\n'
        'User: Call Steven Jones\n'
        'Assistant: {"reply":"Calling Steven Jones.","action":"initiate_call","app_name":"","setting":"","contact_name":"Steven Jones"}\n'
        'User: Open Wi-Fi settings\n'
        'Assistant: {"reply":"Opening Wi-Fi settings.","action":"open_system_setting","app_name":"","setting":"wifi","contact_name":""}\n'
        'User: Create a task to buy milk\n'
        'Assistant: {"reply":"I cannot create tasks offline, but I can help with apps, settings, and calls.","action":"none","app_name":"","setting":"","contact_name":""}\n'
        'User: Set an alarm for 7 am\n'
        'Assistant: {"reply":"I cannot set alarms offline, but I can help with apps, settings, and calls.","action":"none","app_name":"","setting":"","contact_name":""}\n'
        'User: What can you do?\n'
        'Assistant: {"reply":"I can open apps, adjust settings, and help with calls on this device.","action":"none","app_name":"","setting":"","contact_name":""}';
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
      // On-device phonetic/fuzzy matching reads the contact list in-process.
      // The legacy SQL substring lookup remains the fallback.
      var contacts = const <ContactCandidate>[];
      try {
        final all = await _loadAllContacts();
        if (_isStale(generation)) return;
        contacts = rankContacts(name, all);
      } catch (_) {
        // Fall through to the native substring lookup below.
      }
      if (contacts.isEmpty) {
        contacts = await _platform.searchContacts(name);
        if (_isStale(generation)) return;
      }
      if (contacts.isEmpty) {
        await _deliverDeviceReply(
          "I couldn't find a contact named $name.",
          generation,
          language: language,
        );
        return;
      }
      final normalizedQuery = normalizeContactName(name);
      final hasAlternativeName = contacts.any(
        (contact) => normalizeContactName(contact.name) != normalizedQuery,
      );
      final label = hasAlternativeName ? 'matching' : 'named';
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
            'I found ${contacts.length} contacts $label $name. Take a look '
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
          description: 'Call ${contact.name} at ${contact.number}?',
          name: contact.name,
          phoneNumber: contact.number,
        );
        await _deliverDeviceReply(
          'I found ${contact.name} at ${contact.number}. Should I call?',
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
          'I found ${contacts.length} contacts $label $name. Which one '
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

  Future<List<ContactCandidate>> _loadAllContacts() async {
    final now = DateTime.now();
    final fetchedAt = _allContactsFetchedAt;
    if (_allContactsCache != null &&
        fetchedAt != null &&
        now.difference(fetchedAt) < const Duration(seconds: 60)) {
      return _allContactsCache!;
    }
    try {
      final contacts = await _platform.listContacts();
      _allContactsCache = contacts;
      _allContactsFetchedAt = now;
      return contacts;
    } catch (_) {
      if (_allContactsCache != null) return _allContactsCache!;
      rethrow;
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

    if (_modelManager != null) {
      final spoke = await _runLocalTts(text, reply, generation);
      return spoke || _isStale(generation);
    }

    // Legacy/cloud path used when no on-device model manager is configured.
    try {
      final audio = await _api.synthesizeSpeech(text, language: language);
      if (_isStale(generation)) return true;
      _setPipelineState(LocalPipelineState.speaking);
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

  Future<bool> _runLocalTts(
    String text,
    String reply,
    int generation,
  ) async {
    if (_modelManager == null) return false;
    try {
      final bytes = await _synthesizeLocalTts(text);
      if (_isStale(generation)) return true;
      _setPipelineState(LocalPipelineState.speaking);
      await _platform.playAudio(
        bytes,
        'audio/wav',
        followUp: _replyExpectsFollowUp(reply),
      );
      return true;
    } on LocalInferenceException catch (error) {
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

  Future<Uint8List> _synthesizeLocalTts(String text) async {
    final cached = _ttsCache[text];
    if (cached != null) return cached;
    final inFlight = _ttsInFlight[text];
    if (inFlight != null) return inFlight;
    final future = _synthesizeLocalTtsUncached(text);
    _ttsInFlight[text] = future;
    try {
      return await future;
    } finally {
      _ttsInFlight.remove(text);
    }
  }

  Future<Uint8List> _synthesizeLocalTtsUncached(String text) async {
    final cached = _ttsCache[text];
    if (cached != null) return cached;
    final manager = _modelManager;
    if (manager == null) {
      throw const LocalInferenceException(
        'tts_model_unavailable',
        'The on-device voice could not be prepared.',
      );
    }
    try {
      await manager.ensureReady(LocalModelId.piper);
    } on LocalModelException catch (error) {
      throw LocalInferenceException(error.code, error.message);
    } catch (_) {
      throw const LocalInferenceException(
        'tts_model_unavailable',
        'The on-device voice could not be prepared.',
      );
    }
    final tts = _localTts ??= LocalTts();
    final bytes = await tts.synthesizeWavBytes(
      modelPath: manager.filePath(LocalModelId.piper, piperModelRelative),
      lexiconPath: manager.filePath(LocalModelId.piper, lexiconFileName),
      tokensPath: manager.filePath(LocalModelId.piper, piperTokensRelative),
      text: text,
    );
    if (bytes.isEmpty) {
      throw const LocalInferenceException(
        'tts_empty_audio',
        'The on-device voice did not produce any audio.',
      );
    }
    if (_ttsCache.length >= 16) {
      _ttsCache.remove(_ttsCache.keys.first);
    }
    _ttsCache[text] = bytes;
    return bytes;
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
    unawaited(_pipelineStateController.close());
    unawaited(_modelStatusController.close());
    unawaited(_localLlm?.dispose() ?? Future<void>.value());
    unawaited(_localSpeech?.dispose() ?? Future<void>.value());
    unawaited(_localTts?.dispose() ?? Future<void>.value());
    _modelManager?.removeListener(_handleModelManagerChanged);
    _api.close();
    super.dispose();
  }
}
