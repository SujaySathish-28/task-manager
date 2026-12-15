// Named parameters cannot start with an underscore, so dependency fields are
// assigned in the initializer list instead of using initializing formals.
// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/config/app_config.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/models/assistant_profile.dart';
import '../../../core/utils/timezone_service.dart';
import '../../../core/utils/wake_word_profiles.dart';
import '../data/voice_api.dart';
import '../data/voice_platform.dart';

enum VoiceAssistantPhase {
  off,
  starting,
  listening,
  capturing,
  thinking,
  speaking,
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

/// Orchestrates the on-device voice pipeline with the existing voice service.
///
/// The native service owns microphone access, openWakeWord detection, speech
/// recognition, and playback. This controller owns conversation state and
/// calls `/voice/chat`, `/voice/chat/confirm`, and `/voice/speak`.
class VoiceAssistantController extends ChangeNotifier {
  VoiceAssistantController({
    required VoicePlatform platform,
    required VoiceApi api,
    required VoicePermissions permissions,
    TimezoneService? timezoneService,
    this.captureTimeout = AppConfig.wakeWordCaptureTimeout,
    this.sensitivity = AppConfig.wakeWordSensitivity,
  }) : _platform = platform,
       _api = api,
       _permissions = permissions,
       _timezoneService = timezoneService ?? DeviceTimezoneService() {
    _subscription = _platform.events.listen(
      _handleEvent,
      onError: _handleStreamError,
    );
  }

  final VoicePlatform _platform;
  final VoiceApi _api;
  final VoicePermissions _permissions;
  final TimezoneService _timezoneService;
  final Duration captureTimeout;
  final double sensitivity;

  StreamSubscription<VoicePlatformEvent>? _subscription;
  AssistantProfile? _profile;
  VoiceAssistantPhase _phase = VoiceAssistantPhase.off;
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
  bool _initialized = false;
  bool _platformSupported = true;
  bool _microphoneGranted = false;
  bool _speechRecognitionAvailable = true;
  bool _continuous = false;
  bool _sending = false;
  bool _toggleInFlight = false;
  bool _disposed = false;
  int _generation = 0;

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
  String? get notice => _notice;
  String get partialTranscript => _partial;
  DateTime? get lastWakeAt => _lastWakeAt;
  PendingVoiceConfirmation? get pendingConfirmation => _pending;
  PendingDeviceConfirmation? get deviceConfirmation => _deviceConfirmation;
  ContactChoices? get contactChoices => _contactChoices;
  List<VoiceTurn> get turns => List.unmodifiable(_turns);

  bool get busy =>
      _sending ||
      _phase == VoiceAssistantPhase.starting ||
      _phase == VoiceAssistantPhase.capturing ||
      _phase == VoiceAssistantPhase.thinking ||
      _phase == VoiceAssistantPhase.speaking;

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
          'I couldn\'t find a contact named $name.',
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
        'I couldn\'t look up your contacts. Please try again.',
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
    _api.close();
    super.dispose();
  }
}
