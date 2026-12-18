import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

class DeviceAppInfo {
  const DeviceAppInfo({required this.packageName, required this.label});

  final String packageName;
  final String label;

  factory DeviceAppInfo.fromMap(Map<String, dynamic> map) {
    return DeviceAppInfo(
      packageName: map['packageName']?.toString() ?? '',
      label: map['label']?.toString().trim().isNotEmpty == true
          ? map['label'].toString().trim()
          : map['packageName']?.toString() ?? 'the app',
    );
  }
}

class ContactCandidate {
  const ContactCandidate({
    required this.contactId,
    required this.name,
    required this.number,
    this.label = '',
  });

  final String contactId;
  final String name;
  final String number;
  final String label;

  factory ContactCandidate.fromMap(Map<String, dynamic> map) {
    return ContactCandidate(
      contactId: map['contactId']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      number: map['number']?.toString() ?? '',
      label: map['label']?.toString() ?? '',
    );
  }
}

enum VoiceRuntimeState {
  off,
  starting,
  listening,
  capturing,
  thinking,
  speaking,
}

/// Centralized local assistant pipeline states mirrored from the native
/// service and owned by the Dart controller.
enum LocalPipelineState {
  idle,
  wakeWordListening,
  wakeWordDetected,
  activating,
  listening,
  transcribing,
  thinking,
  executingAction,
  speaking,
  waitingForFollowUp,
  error,
}

String localPipelineStateName(LocalPipelineState state) {
  return switch (state) {
    LocalPipelineState.idle => 'idle',
    LocalPipelineState.wakeWordListening => 'wake_word_listening',
    LocalPipelineState.wakeWordDetected => 'wake_word_detected',
    LocalPipelineState.activating => 'activating',
    LocalPipelineState.listening => 'listening',
    LocalPipelineState.transcribing => 'transcribing',
    LocalPipelineState.thinking => 'thinking',
    LocalPipelineState.executingAction => 'executing_action',
    LocalPipelineState.speaking => 'speaking',
    LocalPipelineState.waitingForFollowUp => 'waiting_for_follow_up',
    LocalPipelineState.error => 'error',
  };
}

LocalPipelineState parseLocalPipelineState(Object? value) {
  return switch (value?.toString()) {
    'idle' || 'off' => LocalPipelineState.idle,
    'wake_word_listening' || 'listen' => LocalPipelineState.wakeWordListening,
    'wake_word_detected' => LocalPipelineState.wakeWordDetected,
    'activating' || 'starting' => LocalPipelineState.activating,
    'listening' || 'capturing' => LocalPipelineState.listening,
    'transcribing' => LocalPipelineState.transcribing,
    'thinking' => LocalPipelineState.thinking,
    'executing_action' => LocalPipelineState.executingAction,
    'speaking' => LocalPipelineState.speaking,
    'waiting_for_follow_up' => LocalPipelineState.waitingForFollowUp,
    'error' => LocalPipelineState.error,
    _ => LocalPipelineState.idle,
  };
}

/// Legacy runtime states are kept so existing callers and cloud fallback
/// screens keep working. Native pipeline states map onto the closest legacy
/// value; new code should read [LocalPipelineState] directly.
VoiceRuntimeState parseVoiceRuntimeState(Object? value) {
  return switch (value?.toString()) {
    'starting' || 'activating' || 'wake_word_detected' =>
      VoiceRuntimeState.starting,
    'listening' || 'wake_word_listening' => VoiceRuntimeState.listening,
    'capturing' => VoiceRuntimeState.capturing,
    'thinking' || 'transcribing' || 'executing_action' =>
      VoiceRuntimeState.thinking,
    'speaking' || 'waiting_for_follow_up' => VoiceRuntimeState.speaking,
    _ => VoiceRuntimeState.off,
  };
}

LocalPipelineState pipelineStateFromRuntime(VoiceRuntimeState state) {
  return switch (state) {
    VoiceRuntimeState.off => LocalPipelineState.idle,
    VoiceRuntimeState.starting => LocalPipelineState.activating,
    VoiceRuntimeState.listening => LocalPipelineState.wakeWordListening,
    VoiceRuntimeState.capturing => LocalPipelineState.listening,
    VoiceRuntimeState.thinking => LocalPipelineState.thinking,
    VoiceRuntimeState.speaking => LocalPipelineState.speaking,
  };
}

enum WakeWordModelStatus { unknown, builtIn, unavailable }

class WakeWordModelState {
  const WakeWordModelState({required this.status, this.kind, this.message});

  const WakeWordModelState.unknown()
    : status = WakeWordModelStatus.unknown,
      kind = null,
      message = null;

  final WakeWordModelStatus status;
  final String? kind;
  final String? message;

  bool get isReady => status == WakeWordModelStatus.builtIn;

  factory WakeWordModelState.fromMap(Map<String, dynamic> map) {
    final status = switch (map['status']?.toString()) {
      'builtIn' || 'ready' => WakeWordModelStatus.builtIn,
      'unavailable' ||
      'needsProvisioning' ||
      'failed' => WakeWordModelStatus.unavailable,
      _ => WakeWordModelStatus.unknown,
    };
    return WakeWordModelState(
      status: status,
      kind: map['kind']?.toString(),
      message: map['message']?.toString(),
    );
  }
}

const Set<String> _knownPipelineStates = {
  'idle',
  'wake_word_listening',
  'wake_word_detected',
  'activating',
  'listening',
  'transcribing',
  'thinking',
  'executing_action',
  'speaking',
  'waiting_for_follow_up',
  'error',
};

class VoicePlatformSnapshot {
  const VoicePlatformSnapshot({
    required this.state,
    required this.continuous,
    required this.profileId,
    required this.keyword,
    required this.microphoneGranted,
    required this.speechRecognitionAvailable,
    required this.enabledPreference,
    this.pipelineState,
  });

  final VoiceRuntimeState state;
  final LocalPipelineState? pipelineState;

  LocalPipelineState get effectivePipelineState =>
      pipelineState ?? pipelineStateFromRuntime(state);
  final bool continuous;
  final String? profileId;
  final String? keyword;
  final bool microphoneGranted;
  final bool speechRecognitionAvailable;
  final bool enabledPreference;

  factory VoicePlatformSnapshot.fromMap(Map<String, dynamic> map) {
    final rawState = map['state']?.toString();
    final parsedPipeline = rawState == null
        ? null
        : parseLocalPipelineState(rawState);
    return VoicePlatformSnapshot(
      state: parseVoiceRuntimeState(rawState),
      pipelineState:
          rawState == 'idle' ||
              rawState == 'off' ||
              parsedPipeline != null &&
                  rawState != null &&
                  _knownPipelineStates.contains(rawState)
          ? parsedPipeline
          : null,
      continuous: map['continuous'] == true,
      profileId: map['profileId']?.toString(),
      keyword: map['keyword']?.toString(),
      microphoneGranted: map['microphoneGranted'] == true,
      speechRecognitionAvailable: map['speechRecognitionAvailable'] != false,
      enabledPreference: map['enabledPreference'] == true,
    );
  }
}

sealed class VoicePlatformEvent {
  const VoicePlatformEvent();
}

class VoiceStateEvent extends VoicePlatformEvent {
  const VoiceStateEvent({
    required this.state,
    this.continuous = false,
    this.profileId,
    this.keyword,
    this.message,
    this.pipelineState,
  });

  final VoiceRuntimeState state;
  final LocalPipelineState? pipelineState;
  final bool continuous;
  final String? profileId;
  final String? keyword;
  final String? message;

  LocalPipelineState get effectivePipelineState =>
      pipelineState ?? pipelineStateFromRuntime(state);
}

class VoiceSnapshotEvent extends VoicePlatformEvent {
  const VoiceSnapshotEvent(this.snapshot);

  final VoicePlatformSnapshot snapshot;
}

class WakeWordDetectedEvent extends VoicePlatformEvent {
  const WakeWordDetectedEvent({this.profileId, this.keyword});

  final String? profileId;
  final String? keyword;
}

class VoicePartialEvent extends VoicePlatformEvent {
  const VoicePartialEvent(this.text);

  final String text;
}

class VoiceTranscriptEvent extends VoicePlatformEvent {
  const VoiceTranscriptEvent(this.text);

  final String text;
}

/// Native audio capture finished. The WAV file lives in app-private storage
/// and is handed to the local Whisper recognizer; it is never uploaded.
class VoiceAudioCapturedEvent extends VoicePlatformEvent {
  const VoiceAudioCapturedEvent({
    required this.path,
    required this.durationMs,
    required this.sampleRate,
    this.mimeType = 'audio/wav',
    this.captureId = '',
  });

  final String path;
  final int durationMs;
  final int sampleRate;
  final String mimeType;
  final String captureId;
}

class VoiceStorageInfo {
  const VoiceStorageInfo({
    required this.availableBytes,
    required this.totalBytes,
  });

  const VoiceStorageInfo.unavailable()
    : availableBytes = 0,
      totalBytes = 0;

  final int availableBytes;
  final int totalBytes;

  bool get available => totalBytes > 0;

  factory VoiceStorageInfo.fromMap(Map<String, dynamic> map) {
    final available = (map['availableBytes'] as num?)?.toInt() ?? 0;
    final total = (map['totalBytes'] as num?)?.toInt() ?? 0;
    if (total <= 0) return const VoiceStorageInfo.unavailable();
    return VoiceStorageInfo(availableBytes: available, totalBytes: total);
  }
}

class VoiceSpeechErrorEvent extends VoicePlatformEvent {
  const VoiceSpeechErrorEvent({required this.code, required this.message});

  final String code;
  final String message;
}

class VoiceModelEvent extends VoicePlatformEvent {
  const VoiceModelEvent({
    required this.profileId,
    required this.status,
    this.message,
  });

  final String profileId;
  final String status;
  final String? message;
}

class VoicePlaybackEvent extends VoicePlatformEvent {
  const VoicePlaybackEvent(this.status);

  final String status;
}

class VoicePlatformException implements Exception {
  const VoicePlatformException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Optional native controls added by the local pipeline. Kept as a separate
/// interface so existing VoicePlatform fakes keep implementing the base
/// contract without changes.
abstract interface class LocalVoicePlatformControls {
  Future<void> setStage(String stage);

  Future<VoiceStorageInfo> storageInfo();
}

abstract interface class VoicePlatform {
  Stream<VoicePlatformEvent> get events;

  Future<VoicePlatformSnapshot> getStatus();

  Future<WakeWordModelState> getModelStatus({required String profileId});

  Future<void> startListening({
    required String profileId,
    required String keyword,
    required String locale,
    required Duration captureTimeout,
    double sensitivity = 0.5,
  });

  Future<void> startCapture({
    required String locale,
    required Duration captureTimeout,
  });

  Future<void> startFollowUpCapture({required Duration captureTimeout});

  Future<void> stopListening();

  Future<void> cancelTurn();

  Future<void> finishTurn();

  Future<bool> beginTurn();

  Future<void> stopCaptureEarly();

  Future<void> playAudio(
    Uint8List bytes,
    String mimeType, {
    bool followUp = false,
  });

  Future<void> stopAudio();

  Future<DeviceAppInfo> openApplication(String appName);

  Future<DeviceAppInfo> findUninstallableApplication(String appName);

  Future<void> requestUninstall(String packageName);

  Future<List<ContactCandidate>> searchContacts(String query);

  /// Reads contacts from the device for on-device phonetic/fuzzy matching.
  Future<List<ContactCandidate>> listContacts();

  Future<void> dialNumber(String number);

  Future<void> openSystemSetting(String setting);
}

class MethodChannelVoicePlatform
    implements VoicePlatform, LocalVoicePlatformControls {
  MethodChannelVoicePlatform({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel =
           methodChannel ??
           const MethodChannel('com.taskflow.taskflow_mobile/assistant'),
       _eventChannel =
           eventChannel ??
           const EventChannel('com.taskflow.taskflow_mobile/assistant_events');

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  late final Stream<VoicePlatformEvent> _events = _eventChannel
      .receiveBroadcastStream()
      .map<VoicePlatformEvent?>(_parseEvent)
      .where((event) => event != null)
      .cast<VoicePlatformEvent>();

  @override
  Stream<VoicePlatformEvent> get events => _events;

  @override
  Future<VoicePlatformSnapshot> getStatus() async {
    final map = await _invokeMap('getStatus');
    return VoicePlatformSnapshot.fromMap(map);
  }

  @override
  Future<WakeWordModelState> getModelStatus({required String profileId}) async {
    final map = await _invokeMap('modelStatus', {'profileId': profileId});
    return WakeWordModelState.fromMap(map);
  }

  @override
  Future<void> startListening({
    required String profileId,
    required String keyword,
    required String locale,
    required Duration captureTimeout,
    double sensitivity = 0.5,
  }) async {
    await _invokeBool('startListening', {
      'profileId': profileId,
      'keyword': keyword,
      'locale': locale,
      'timeoutMs': captureTimeout.inMilliseconds,
      'sensitivity': sensitivity,
    });
  }

  @override
  Future<void> startCapture({
    required String locale,
    required Duration captureTimeout,
  }) async {
    await _invokeBool('startCapture', {
      'locale': locale,
      'timeoutMs': captureTimeout.inMilliseconds,
    });
  }

  @override
  Future<void> startFollowUpCapture({required Duration captureTimeout}) async {
    await _invokeBool('followUpCapture', {
      'timeoutMs': captureTimeout.inMilliseconds,
    });
  }

  @override
  Future<void> stopListening() async {
    await _invokeBool('stopListening');
  }

  @override
  Future<void> cancelTurn() async {
    await _invokeBool('cancelTurn');
  }

  @override
  Future<void> finishTurn() async {
    await _invokeBool('finishTurn');
  }

  @override
  Future<bool> beginTurn() async {
    try {
      return await _methodChannel.invokeMethod<bool>('beginTurn') ?? false;
    } on PlatformException catch (error) {
      throw VoicePlatformException(
        error.code,
        error.message ?? 'The assistant could not begin the turn.',
      );
    } on MissingPluginException {
      throw const VoicePlatformException(
        'unsupported_platform',
        'Voice features are only available in the Android app.',
      );
    }
  }

  @override
  Future<void> stopCaptureEarly() async {
    await _invokeBool('stopCaptureEarly');
  }

  @override
  Future<void> playAudio(
    Uint8List bytes,
    String mimeType, {
    bool followUp = false,
  }) async {
    await _invokeBool('playAudio', {
      'bytes': bytes,
      'mimeType': mimeType,
      'followUp': followUp,
    });
  }

  @override
  Future<void> stopAudio() async {
    await _invokeBool('stopAudio');
  }

  @override
  Future<void> setStage(String stage) async {
    try {
      await _invokeBool('setStage', {'stage': stage});
    } on VoicePlatformException {
      // Stage hints are best-effort mirroring; native state events remain
      // authoritative.
    }
  }

  @override
  Future<VoiceStorageInfo> storageInfo() async {
    try {
      final map = await _invokeMap('storageInfo');
      return VoiceStorageInfo.fromMap(map);
    } on VoicePlatformException catch (error) {
      if (error.code == 'missing_plugin') {
        return const VoiceStorageInfo.unavailable();
      }
      return const VoiceStorageInfo.unavailable();
    }
  }

  @override
  Future<DeviceAppInfo> openApplication(String appName) async {
    final map = await _invokeMap('openApplication', {'appName': appName});
    return DeviceAppInfo.fromMap(map);
  }

  @override
  Future<DeviceAppInfo> findUninstallableApplication(String appName) async {
    final map = await _invokeMap('findUninstallableApplication', {
      'appName': appName,
    });
    return DeviceAppInfo.fromMap(map);
  }

  @override
  Future<void> requestUninstall(String packageName) async {
    await _invokeMap('requestUninstall', {'packageName': packageName});
  }

  @override
  Future<List<ContactCandidate>> searchContacts(String query) async {
    final map = await _invokeMap('searchContacts', {'query': query});
    return _parseContacts(map['contacts']);
  }

  @override
  Future<List<ContactCandidate>> listContacts() async {
    final map = await _invokeMap('listContacts');
    return _parseContacts(map['contacts']);
  }

  List<ContactCandidate> _parseContacts(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (item) => ContactCandidate.fromMap(Map<String, dynamic>.from(item)),
        )
        .where(
          (contact) => contact.name.isNotEmpty && contact.number.isNotEmpty,
        )
        .toList(growable: false);
  }

  @override
  Future<void> dialNumber(String number) async {
    await _invokeMap('dialNumber', {'number': number});
  }

  @override
  Future<void> openSystemSetting(String setting) async {
    await _invokeMap('openSystemSetting', {'setting': setting});
  }

  Future<Map<String, dynamic>> _invokeMap(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      final result = await _methodChannel.invokeMethod<Map<Object?, Object?>>(
        method,
        arguments,
      );
      if (result == null) {
        throw const VoicePlatformException(
          'empty_response',
          'The assistant returned an empty response.',
        );
      }
      return Map<String, dynamic>.from(result);
    } on PlatformException catch (error) {
      throw VoicePlatformException(
        error.code,
        error.message ?? 'The assistant could not complete that action.',
      );
    } on MissingPluginException {
      throw const VoicePlatformException(
        'unsupported_platform',
        'Voice features are only available in the Android app.',
      );
    }
  }

  Future<void> _invokeBool(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      await _methodChannel.invokeMethod<bool>(method, arguments);
    } on PlatformException catch (error) {
      throw VoicePlatformException(
        error.code,
        error.message ?? 'The assistant could not complete that action.',
      );
    } on MissingPluginException {
      throw const VoicePlatformException(
        'unsupported_platform',
        'Voice features are only available in the Android app.',
      );
    }
  }

  VoicePlatformEvent? _parseEvent(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    return switch (map['type']?.toString()) {
      'state' => VoiceStateEvent(
        state: parseVoiceRuntimeState(map['state']),
        pipelineState: _parsePipelineStateField(map['state']),
        continuous: map['continuous'] == true,
        profileId: map['profileId']?.toString(),
        keyword: map['keyword']?.toString(),
        message: map['message']?.toString(),
      ),
      'status' => VoiceSnapshotEvent(VoicePlatformSnapshot.fromMap(map)),
      'audioCaptured' => VoiceAudioCapturedEvent(
        path: map['path']?.toString() ?? '',
        durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
        sampleRate: (map['sampleRate'] as num?)?.toInt() ?? 16000,
        mimeType: map['mimeType']?.toString() ?? 'audio/wav',
        captureId: map['captureId']?.toString() ?? '',
      ),
      'wake' => WakeWordDetectedEvent(
        profileId: map['profileId']?.toString(),
        keyword: map['keyword']?.toString(),
      ),
      'partial' => VoicePartialEvent(map['text']?.toString() ?? ''),
      'transcript' => VoiceTranscriptEvent(map['text']?.toString() ?? ''),
      'speechError' => VoiceSpeechErrorEvent(
        code: map['code']?.toString() ?? 'assistant_error',
        message:
            map['message']?.toString() ??
            'The assistant could not complete that action.',
      ),
      'model' => VoiceModelEvent(
        profileId: map['profileId']?.toString() ?? '',
        status: map['status']?.toString() ?? '',
        message: map['message']?.toString(),
      ),
      'playback' => VoicePlaybackEvent(map['status']?.toString() ?? ''),
      _ => null,
    };
  }

  LocalPipelineState? _parsePipelineStateField(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString();
    if (value == 'off' || value == 'starting' || value == 'capturing') {
      return null;
    }
    return parseLocalPipelineState(value);
  }
}

abstract interface class VoicePermissions {
  Future<bool> ensureMicrophone();
  Future<bool> microphoneGranted();
  Future<bool> ensureContacts();
  Future<bool> ensurePhoneCall();
  Future<bool> ensureNotifications();
  Future<bool> openSettings();
}

class PermissionHandlerVoicePermissions implements VoicePermissions {
  @override
  Future<bool> ensureMicrophone() async {
    try {
      final status = await Permission.microphone.request();
      return status.isGranted || status.isLimited;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> microphoneGranted() async {
    try {
      final status = await Permission.microphone.status;
      return status.isGranted || status.isLimited;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> ensureContacts() async {
    try {
      final status = await Permission.contacts.request();
      return status.isGranted || status.isLimited;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> ensurePhoneCall() async {
    try {
      final status = await Permission.phone.request();
      return status.isGranted;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> ensureNotifications() async {
    try {
      final status = await Permission.notification.request();
      return status.isGranted || status.isLimited;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openSettings() async {
    try {
      return await openAppSettings();
    } catch (_) {
      return false;
    }
  }
}
