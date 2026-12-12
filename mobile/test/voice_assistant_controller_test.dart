import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/models/assistant_profile.dart';
import 'package:taskflow_mobile/core/utils/timezone_service.dart';
import 'package:taskflow_mobile/features/assistant/data/voice_api.dart';
import 'package:taskflow_mobile/features/assistant/data/voice_platform.dart';
import 'package:taskflow_mobile/features/assistant/presentation/voice_assistant_controller.dart';

AssistantProfile buildProfile({
  String wakeWordProfile = 'magnus',
  bool voiceEnabled = true,
  bool voiceRepliesEnabled = true,
}) {
  return AssistantProfile(
    displayName: 'Magnus',
    wakeWordProfile: wakeWordProfile,
    supportedWakeWords: const ['magnus', 'jarvis', 'nova', 'friday', 'athena'],
    voiceEnabled: voiceEnabled,
    voiceRepliesEnabled: voiceRepliesEnabled,
    voiceLanguage: 'en',
    notificationPreferences: const NotificationPreferences(),
    onboardingCompleted: true,
  );
}

class FakeVoicePlatform implements VoicePlatform {
  final StreamController<VoicePlatformEvent> _events =
      StreamController<VoicePlatformEvent>.broadcast();

  final List<String> calls = [];
  final List<Uint8List> playedAudio = [];
  VoiceRuntimeState state = VoiceRuntimeState.off;
  WakeWordModelState model = const WakeWordModelState(
    status: WakeWordModelStatus.ready,
    kind: 'custom',
    message: 'Ready.',
  );
  bool throwOnPlayback = false;
  bool startListeningError = false;

  @override
  Stream<VoicePlatformEvent> get events => _events.stream;

  void emit(VoicePlatformEvent event) => _events.add(event);

  Future<void> close() => _events.close();

  @override
  Future<VoicePlatformSnapshot> getStatus() async {
    return VoicePlatformSnapshot(
      state: state,
      continuous: state == VoiceRuntimeState.listening,
      profileId: 'magnus',
      keyword: 'Magnus',
      microphoneGranted: true,
      speechRecognitionAvailable: true,
      enabledPreference: false,
    );
  }

  @override
  Future<WakeWordModelState> getModelStatus({
    required String profileId,
    required String keyword,
  }) async {
    calls.add('getModelStatus');
    return model;
  }

  @override
  Future<WakeWordModelState> provisionModel({
    required String profileId,
    required String keyword,
    required String accessKey,
  }) async {
    calls.add('provisionModel');
    if (model.status == WakeWordModelStatus.failed) {
      throw VoicePlatformException(
        'access_key_rejected',
        model.message ?? 'Rejected.',
      );
    }
    model = const WakeWordModelState(
      status: WakeWordModelStatus.ready,
      kind: 'custom',
      message: 'Ready.',
    );
    return model;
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
    calls.add('startListening');
    if (startListeningError) {
      throw const VoicePlatformException(
        'wakeWordStartFailed',
        'Wake word failed.',
      );
    }
  }

  @override
  Future<void> startCapture({
    required String locale,
    required Duration captureTimeout,
  }) async {
    calls.add('startCapture');
  }

  @override
  Future<void> stopListening() async {
    calls.add('stopListening');
  }

  @override
  Future<void> cancelTurn() async {
    calls.add('cancelTurn');
  }

  @override
  Future<void> finishTurn() async {
    calls.add('finishTurn');
  }

  @override
  Future<bool> beginTurn() async {
    calls.add('beginTurn');
    return true;
  }

  @override
  Future<void> stopCaptureEarly() async {
    calls.add('stopCaptureEarly');
  }

  @override
  Future<void> playAudio(Uint8List bytes, String mimeType) async {
    calls.add('playAudio');
    if (throwOnPlayback) {
      throw const VoicePlatformException(
        'service_not_running',
        'The assistant is not running.',
      );
    }
    playedAudio.add(bytes);
  }

  @override
  Future<void> stopAudio() async {
    calls.add('stopAudio');
  }
}

class FakeVoiceApi implements VoiceApi {
  final List<({String transcript, List<Map<String, String>> history})>
  chatCalls = [];
  final List<String> spokenTexts = [];
  VoiceChatResult chatResult = const VoiceChatResult(reply: 'Done.');
  VoiceChatResult? confirmResult;
  bool closed = false;

  @override
  Future<VoiceChatResult> chat({
    required String transcript,
    required List<Map<String, String>> history,
    required String timezone,
    String? language,
  }) async {
    chatCalls.add((transcript: transcript, history: history));
    return chatResult;
  }

  @override
  Future<VoiceChatResult> confirm(String pendingId) async {
    return confirmResult ?? const VoiceChatResult(reply: 'Confirmed.');
  }

  @override
  Future<VoiceAudio> synthesizeSpeech(String text, {String? language}) async {
    spokenTexts.add(text);
    return VoiceAudio(
      bytes: Uint8List.fromList(const [1, 2, 3]),
      mimeType: 'audio/mpeg',
    );
  }

  @override
  void close() {
    closed = true;
  }
}

class FakeVoicePermissions implements VoicePermissions {
  bool granted = true;
  int microphoneRequests = 0;

  @override
  Future<bool> ensureMicrophone() async {
    microphoneRequests++;
    return granted;
  }

  @override
  Future<bool> microphoneGranted() async => granted;

  @override
  Future<bool> ensureNotifications() async => true;

  @override
  Future<bool> openSettings() async => true;
}

class FakeTimezoneService implements TimezoneService {
  @override
  Future<String> current() async => 'Asia/Kolkata';
}

void main() {
  group('VoiceAssistantController', () {
    late FakeVoicePlatform platform;
    late FakeVoiceApi api;
    late FakeVoicePermissions permissions;
    late VoiceAssistantController controller;

    setUp(() {
      platform = FakeVoicePlatform();
      api = FakeVoiceApi();
      permissions = FakeVoicePermissions();
      controller = VoiceAssistantController(
        platform: platform,
        api: api,
        permissions: permissions,
        timezoneService: FakeTimezoneService(),
        porcupineAccessKey: 'test-key',
      );
      addTearDown(() async {
        controller.dispose();
        await platform.close();
      });
    });

    test('initialize applies the native service snapshot', () async {
      controller.updateProfile(buildProfile());
      await controller.initialize();

      expect(controller.initialized, isTrue);
      expect(controller.platformSupported, isTrue);
      expect(controller.microphoneGranted, isTrue);
      expect(controller.phase, VoiceAssistantPhase.off);
    });

    test('push-to-talk sends the transcript and requests a spoken reply',
        () async {
      controller.updateProfile(buildProfile());
      await controller.initialize();

      final started = await controller.pushToTalk();
      expect(started, isTrue);
      expect(platform.calls, contains('startCapture'));

      platform.emit(const VoiceTranscriptEvent('What is due today?'));
      await pumpEventQueue();

      expect(api.chatCalls, hasLength(1));
      expect(api.chatCalls.single.transcript, 'What is due today?');
      expect(controller.turns, hasLength(2));
      expect(controller.turns.first.text, 'What is due today?');
      expect(controller.turns.last.text, 'Done.');
      expect(api.spokenTexts, ['Done.']);
      expect(platform.playedAudio, hasLength(1));
      expect(controller.error, isNull);
    });

    test('skips synthesis and finishes the turn when replies are disabled',
        () async {
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();

      await controller.pushToTalk();
      platform.emit(const VoiceTranscriptEvent('Show my tasks'));
      await pumpEventQueue();

      expect(api.chatCalls, hasLength(1));
      expect(api.spokenTexts, isEmpty);
      expect(platform.calls, contains('finishTurn'));
      expect(platform.calls, isNot(contains('playAudio')));
    });

    test('surfaces a pending confirmation and confirms it', () async {
      const pending = PendingVoiceConfirmation(
        id: 'pending-1',
        tool: 'delete_task',
        description: 'Delete “Study”?',
      );
      api.chatResult = const VoiceChatResult(
        reply: 'Should I delete it?',
        pendingConfirmation: pending,
      );
      api.confirmResult = const VoiceChatResult(reply: 'Deleted.');
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();

      await controller.sendTextCommand('Delete the Study task');
      expect(controller.pendingConfirmation?.id, 'pending-1');

      await controller.confirmPending();

      expect(controller.pendingConfirmation, isNull);
      expect(controller.turns.last.text, 'Deleted.');
      expect(controller.error, isNull);
    });

    test('enableListening refuses to start without an access key', () async {
      controller.dispose();
      controller = VoiceAssistantController(
        platform: platform,
        api: api,
        permissions: permissions,
        timezoneService: FakeTimezoneService(),
        porcupineAccessKey: '',
      );
      controller.updateProfile(buildProfile());
      await controller.initialize();

      final started = await controller.enableListening();

      expect(started, isFalse);
      expect(controller.error, contains('Picovoice access key'));
      expect(platform.calls, isNot(contains('startListening')));
    });

    test('enableListening starts native wake-word detection when ready',
        () async {
      controller.updateProfile(buildProfile(wakeWordProfile: 'jarvis'));
      await controller.initialize();

      final started = await controller.enableListening();

      expect(started, isTrue);
      expect(controller.continuous, isTrue);
      expect(platform.calls, contains('startListening'));
      expect(permissions.microphoneRequests, 1);
    });

    test('reports a rejected access key during model provisioning', () async {
      platform.model = const WakeWordModelState(
        status: WakeWordModelStatus.failed,
        message: 'Picovoice rejected the access key.',
      );
      controller.updateProfile(buildProfile());
      await controller.initialize();

      final prepared = await controller.provisionWakeWord();

      expect(prepared, isFalse);
      expect(controller.modelStatus.status, WakeWordModelStatus.failed);
      expect(controller.error, 'Picovoice rejected the access key.');
    });

    test('typed commands still work when native playback is unavailable',
        () async {
      platform.throwOnPlayback = true;
      controller.updateProfile(buildProfile());
      await controller.initialize();

      await controller.sendTextCommand('Hello');

      expect(api.chatCalls, hasLength(1));
      expect(controller.turns, hasLength(2));
      expect(controller.error, isNull);
      expect(platform.calls, contains('finishTurn'));
    });

    test('transcript history is sent with the next turn', () async {
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();

      await controller.sendTextCommand('Create a task');
      await controller.sendTextCommand('Mark it done');

      expect(api.chatCalls, hasLength(2));
      expect(api.chatCalls.last.history, [
        {'role': 'user', 'content': 'Create a task'},
        {'role': 'assistant', 'content': 'Done.'},
      ]);
    });

    test('stopListening clears the wake-word state', () async {
      controller.updateProfile(buildProfile());
      await controller.initialize();
      await controller.enableListening();

      final stopped = await controller.stopListening();

      expect(stopped, isTrue);
      expect(controller.continuous, isFalse);
      expect(controller.phase, VoiceAssistantPhase.off);
      expect(platform.calls, contains('stopListening'));
    });

    test('dispose closes the voice API', () {
      final localApi = FakeVoiceApi();
      final localController = VoiceAssistantController(
        platform: platform,
        api: localApi,
        permissions: permissions,
        timezoneService: FakeTimezoneService(),
        porcupineAccessKey: 'test-key',
      );

      localController.dispose();

      expect(localApi.closed, isTrue);
    });
  });
}
