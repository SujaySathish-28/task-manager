import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

enum VoiceRuntimeState { off, starting, listening, capturing, thinking, speaking }

VoiceRuntimeState parseVoiceRuntimeState(Object? value) {
  return switch (value?.toString()) {
    'starting' => VoiceRuntimeState.starting,
    'listening' => VoiceRuntimeState.listening,
    'capturing' => VoiceRuntimeState.capturing,
    'thinking' => VoiceRuntimeState.thinking,
    'speaking' => VoiceRuntimeState.speaking,
    _ => VoiceRuntimeState.off,
  };
}

enum WakeWordModelStatus {
  unknown,
  builtIn,
  ready,
  needsProvisioning,
  failed,
}

class WakeWordModelState {
  const WakeWordModelState({
    required this.status,
    this.kind,
    this.message,
  });

  const WakeWordModelState.unknown()
    : status = WakeWordModelStatus.unknown,
      kind = null,
      message = null;

  final WakeWordModelStatus status;
  final String? kind;
  final String? message;

  bool get isReady =>
      status == WakeWordModelStatus.builtIn || status == WakeWordModelStatus.ready;

  factory WakeWordModelState.fromMap(Map<String, dynamic> map) {
    final status = switch (map['status']?.toString()) {
      'builtIn' => WakeWordModelStatus.builtIn,
      'ready' => WakeWordModelStatus.ready,
      'needsProvisioning' => WakeWordModelStatus.needsProvisioning,
      'failed' => WakeWordModelStatus.failed,
      _ => WakeWordModelStatus.unknown,
    };
    return WakeWordModelState(
      status: status,
      kind: map['kind']?.toString(),
      message: map['message']?.toString(),
    );
  }
}

class VoicePlatformSnapshot {
  const VoicePlatformSnapshot({
    required this.state,
    required this.continuous,
    required this.profileId,
    required this.keyword,
    required this.microphoneGranted,
    required this.speechRecognitionAvailable,
    required this.enabledPreference,
  });

  final VoiceRuntimeState state;
  final bool continuous;
  final String? profileId;
  final String? keyword;
  final bool microphoneGranted;
  final bool speechRecognitionAvailable;
  final bool enabledPreference;

  factory VoicePlatformSnapshot.fromMap(Map<String, dynamic> map) {
    return VoicePlatformSnapshot(
      state: parseVoiceRuntimeState(map['state']),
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
  });

  final VoiceRuntimeState state;
  final bool continuous;
  final String? profileId;
  final String? keyword;
  final String? message;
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

abstract interface class VoicePlatform {
  Stream<VoicePlatformEvent> get events;

  Future<VoicePlatformSnapshot> getStatus();

  Future<WakeWordModelState> getModelStatus({
    required String profileId,
    required String keyword,
  });

  Future<WakeWordModelState> provisionModel({
    required String profileId,
    required String keyword,
    required String accessKey,
  });

  Future<void> startListening({
    required String profileId,
    required String keyword,
    required String accessKey,
    required String locale,
    required Duration captureTimeout,
    double sensitivity = 0.5,
  });

  Future<void> startCapture({
    required String locale,
    required Duration captureTimeout,
  });

  Future<void> stopListening();

  Future<void> cancelTurn();

  Future<void> finishTurn();

  Future<bool> beginTurn();

  Future<void> stopCaptureEarly();

  Future<void> playAudio(Uint8List bytes, String mimeType);

  Future<void> stopAudio();
}

class MethodChannelVoicePlatform implements VoicePlatform {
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
  Future<WakeWordModelState> getModelStatus({
    required String profileId,
    required String keyword,
  }) async {
    final map = await _invokeMap('modelStatus', {'profileId': profileId});
    return WakeWordModelState.fromMap(map);
  }

  @override
  Future<WakeWordModelState> provisionModel({
    required String profileId,
    required String keyword,
    required String accessKey,
  }) async {
    final map = await _invokeMap('provisionModel', {
      'profileId': profileId,
      'keyword': keyword,
      'accessKey': accessKey,
    });
    return WakeWordModelState.fromMap(map);
  }

  @override
  Future<void> startListening({
    required String profileId,
    required String keyword,
    required String accessKey,
    required String locale,
    required Duration captureTimeout,
    double sensitivity = 0.5,
  }) async {
    await _invokeBool('startListening', {
      'profileId': profileId,
      'keyword': keyword,
      'accessKey': accessKey,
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
  Future<void> playAudio(Uint8List bytes, String mimeType) async {
    await _invokeBool('playAudio', {'bytes': bytes, 'mimeType': mimeType});
  }

  @override
  Future<void> stopAudio() async {
    await _invokeBool('stopAudio');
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
        continuous: map['continuous'] == true,
        profileId: map['profileId']?.toString(),
        keyword: map['keyword']?.toString(),
        message: map['message']?.toString(),
      ),
      'status' => VoiceSnapshotEvent(VoicePlatformSnapshot.fromMap(map)),
      'wake' => WakeWordDetectedEvent(
        profileId: map['profileId']?.toString(),
        keyword: map['keyword']?.toString(),
      ),
      'partial' => VoicePartialEvent(map['text']?.toString() ?? ''),
      'transcript' => VoiceTranscriptEvent(map['text']?.toString() ?? ''),
      'speechError' => VoiceSpeechErrorEvent(
        code: map['code']?.toString() ?? 'assistant_error',
        message:
            map['message']?.toString() ?? 'The assistant could not complete that action.',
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
}

abstract interface class VoicePermissions {
  Future<bool> ensureMicrophone();
  Future<bool> microphoneGranted();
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
