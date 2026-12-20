import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/models/assistant_profile.dart';
import 'package:taskflow_mobile/core/utils/timezone_service.dart';
import 'package:taskflow_mobile/features/assistant/data/local_model_manager.dart';
import 'package:taskflow_mobile/features/assistant/data/voice_api.dart';
import 'package:taskflow_mobile/features/assistant/data/voice_platform.dart';
import 'package:taskflow_mobile/features/assistant/presentation/voice_assistant_controller.dart'
    as AssistantController;

AssistantProfile buildProfile({
  String wakeWordProfile = 'jarvis',
  bool voiceEnabled = true,
  bool voiceRepliesEnabled = true,
}) {
  return AssistantProfile(
    displayName: 'Magnus',
    wakeWordProfile: wakeWordProfile,
    supportedWakeWords: const ['jarvis'],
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
  final List<bool> followUps = [];
  final List<String> contactQueries = [];
  final List<String> dialedNumbers = [];
  final List<String> uninstalledPackages = [];
  final List<String> openedSettings = [];
  List<ContactCandidate> contacts = const [];
  List<ContactCandidate>? allContacts;
  DeviceAppInfo? uninstallApp;
  VoicePlatformException? openApplicationError;
  VoicePlatformException? uninstallLookupError;
  VoicePlatformException? contactsSearchError;
  VoicePlatformException? dialError;
  VoicePlatformException? uninstallRequestError;
  VoicePlatformException? settingError;
  VoiceRuntimeState state = VoiceRuntimeState.off;
  WakeWordModelState model = const WakeWordModelState(
    status: WakeWordModelStatus.builtIn,
    kind: 'bundled',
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
      profileId: 'jarvis',
      keyword: 'Hey Jarvis',
      microphoneGranted: true,
      speechRecognitionAvailable: true,
      enabledPreference: false,
    );
  }

  @override
  Future<WakeWordModelState> getModelStatus({required String profileId}) async {
    calls.add('getModelStatus');
    return model;
  }

  @override
  Future<void> startListening({
    required String profileId,
    required String keyword,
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
  Future<void> startFollowUpCapture({required Duration captureTimeout}) async {
    calls.add('startFollowUpCapture');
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
  Future<void> playAudio(
    Uint8List bytes,
    String mimeType, {
    bool followUp = false,
  }) async {
    calls.add('playAudio');
    followUps.add(followUp);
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

  @override
  Future<DeviceAppInfo> openApplication(String appName) async {
    calls.add('openApplication');
    if (openApplicationError != null) throw openApplicationError!;
    return DeviceAppInfo(
      packageName: 'com.example.${appName.toLowerCase()}',
      label: appName,
    );
  }

  @override
  Future<DeviceAppInfo> findUninstallableApplication(String appName) async {
    calls.add('findUninstallableApplication');
    if (uninstallLookupError != null) throw uninstallLookupError!;
    return uninstallApp ??
        DeviceAppInfo(
          packageName: 'com.example.${appName.toLowerCase()}',
          label: appName,
        );
  }

  @override
  Future<void> requestUninstall(String packageName) async {
    calls.add('requestUninstall');
    if (uninstallRequestError != null) throw uninstallRequestError!;
    uninstalledPackages.add(packageName);
  }

  @override
  Future<List<ContactCandidate>> searchContacts(String query) async {
    calls.add('searchContacts');
    contactQueries.add(query);
    if (contactsSearchError != null) throw contactsSearchError!;
    return contacts;
  }

  @override
  Future<List<ContactCandidate>> listContacts() async {
    calls.add('listContacts');
    return allContacts ?? const [];
  }

  @override
  Future<void> dialNumber(String number) async {
    calls.add('dialNumber');
    if (dialError != null) throw dialError!;
    dialedNumbers.add(number);
  }

  @override
  Future<void> openSystemSetting(String setting) async {
    calls.add('openSystemSetting');
    if (settingError != null) throw settingError!;
    openedSettings.add(setting);
  }
}

class FakeVoiceApi implements VoiceApi {
  final List<({String transcript, List<Map<String, String>> history})>
  chatCalls = [];
  final List<String> spokenTexts = [];
  VoiceChatResult chatResult = const VoiceChatResult(reply: 'Done.');
  VoiceChatResult? confirmResult;
  Completer<VoiceChatResult>? chatCompleter;
  bool closed = false;

  @override
  Future<VoiceChatResult> chat({
    required String transcript,
    required List<Map<String, String>> history,
    required String timezone,
    String? language,
  }) async {
    chatCalls.add((transcript: transcript, history: history));
    final pending = chatCompleter;
    if (pending != null) return pending.future;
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
  bool contactsGranted = true;
  bool callGranted = true;
  int microphoneRequests = 0;
  int contactRequests = 0;
  int callRequests = 0;

  @override
  Future<bool> ensureMicrophone() async {
    microphoneRequests++;
    return granted;
  }

  @override
  Future<bool> microphoneGranted() async => granted;

  @override
  Future<bool> ensureContacts() async {
    contactRequests++;
    return contactsGranted;
  }

  @override
  Future<bool> ensurePhoneCall() async {
    callRequests++;
    return callGranted;
  }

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
  group('AssistantController.VoiceAssistantController', () {
    late FakeVoicePlatform platform;
    late FakeVoiceApi api;
    late FakeVoicePermissions permissions;
    late AssistantController.VoiceAssistantController controller;

    setUp(() {
      platform = FakeVoicePlatform();
      api = FakeVoiceApi();
      permissions = FakeVoicePermissions();
      controller = AssistantController.VoiceAssistantController(
        platform: platform,
        api: api,
        permissions: permissions,
        timezoneService: FakeTimezoneService(),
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
      expect(controller.phase, AssistantController.VoiceAssistantPhase.off);
    });

    test(
      'push-to-talk sends the transcript and requests a spoken reply',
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
        expect(platform.followUps, [false]);
        expect(controller.error, isNull);
      },
    );

    test(
      'asks the native service to reopen the mic after a question',
      () async {
        api.chatResult = const VoiceChatResult(
          reply: 'What priority and due date should it have?',
        );
        controller.updateProfile(buildProfile());
        await controller.initialize();

        await controller.pushToTalk();
        platform.emit(const VoiceTranscriptEvent('Create a task called study'));
        await pumpEventQueue();

        expect(api.chatCalls, hasLength(1));
        expect(api.spokenTexts, ['What priority and due date should it have?']);
        expect(platform.followUps, [true]);
      },
    );

    test('reopens the mic for a question when replies are muted', () async {
      api.chatResult = const VoiceChatResult(
        reply: 'What priority and due date should it have?',
      );
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();

      await controller.pushToTalk();
      platform.emit(const VoiceTranscriptEvent('Create a task called study'));
      await pumpEventQueue();

      expect(platform.calls, contains('startFollowUpCapture'));
      expect(platform.calls, isNot(contains('playAudio')));
    });

    test(
      'skips synthesis and finishes the turn when replies are disabled',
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
      },
    );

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

    test('enableListening reports an unavailable bundled model', () async {
      platform.model = const WakeWordModelState(
        status: WakeWordModelStatus.unavailable,
        message: 'The bundled wake-word model is missing.',
      );
      controller.updateProfile(buildProfile());
      await controller.initialize();

      final started = await controller.enableListening();

      expect(started, isFalse);
      expect(controller.error, contains('bundled wake-word model'));
      expect(platform.calls, contains('getModelStatus'));
      expect(platform.calls, isNot(contains('startListening')));
    });

    test('enableListening starts the built-in wake-word engine', () async {
      controller.updateProfile(buildProfile());
      await controller.initialize();

      final started = await controller.enableListening();

      expect(started, isTrue);
      expect(controller.continuous, isTrue);
      expect(controller.keyword, 'Hey Jarvis');
      expect(controller.modelStatus.status, WakeWordModelStatus.builtIn);
      expect(platform.calls, contains('startListening'));
      expect(permissions.microphoneRequests, 1);
    });

    test(
      'legacy wake-word profiles fall back to the bundled Jarvis model',
      () async {
        controller.updateProfile(buildProfile(wakeWordProfile: 'athena'));
        await controller.initialize();

        final started = await controller.enableListening();

        expect(started, isTrue);
        expect(controller.keyword, 'Hey Jarvis');
        expect(controller.modelStatus.status, WakeWordModelStatus.builtIn);
        expect(platform.calls, contains('startListening'));
      },
    );

    test(
      'typed commands still work when native playback is unavailable',
      () async {
        platform.throwOnPlayback = true;
        controller.updateProfile(buildProfile());
        await controller.initialize();

        await controller.sendTextCommand('Hello');

        expect(api.chatCalls, hasLength(1));
        expect(controller.turns, hasLength(2));
        expect(controller.error, isNull);
        expect(platform.calls, contains('finishTurn'));
      },
    );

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

    test(
      'duplicate transcript events during a turn do not add extra user turns',
      () async {
        api.chatCompleter = Completer<VoiceChatResult>();
        controller.updateProfile(buildProfile());
        await controller.initialize();

        await controller.pushToTalk();
        platform.emit(const VoiceTranscriptEvent('Open YouTube'));
        await pumpEventQueue();
        platform.emit(const VoiceTranscriptEvent('Open YouTube'));
        await pumpEventQueue();

        expect(api.chatCalls, hasLength(1));
        expect(
          controller.turns.where(
            (turn) => turn.role == AssistantController.VoiceTurnRole.user,
          ),
          hasLength(1),
        );

        api.chatCompleter!.complete(const VoiceChatResult(reply: 'Done.'));
        await pumpEventQueue();
        platform.emit(const VoiceStateEvent(state: VoiceRuntimeState.off));
        await pumpEventQueue();

        // A deliberate repeat after the turn completes is still accepted.
        await controller.pushToTalk();
        platform.emit(const VoiceTranscriptEvent('Open YouTube'));
        await pumpEventQueue();

        expect(api.chatCalls, hasLength(2));
        expect(
          controller.turns.where(
            (turn) => turn.role == AssistantController.VoiceTurnRole.user,
          ),
          hasLength(2),
        );
      },
    );

    test('cleanSpeechTranscript collapses repeated transcript words before display', () async {
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();

      await controller.pushToTalk();
      platform.emit(const VoiceTranscriptEvent('Open YouTube. Open YouTube.'));
      await pumpEventQueue();

      expect(api.chatCalls.single.transcript, 'Open YouTube.');
      expect(controller.turns.first.text, 'Open YouTube.');
    });

    test('stopListening clears the wake-word state', () async {
      controller.updateProfile(buildProfile());
      await controller.initialize();
      await controller.enableListening();

      final stopped = await controller.stopListening();

      expect(stopped, isTrue);
      expect(controller.continuous, isFalse);
      expect(controller.phase, AssistantController.VoiceAssistantPhase.off);
      expect(platform.calls, contains('stopListening'));
    });

    test('dispose closes the voice API', () {
      final localApi = FakeVoiceApi();
      final localController = AssistantController.VoiceAssistantController(
        platform: platform,
        api: localApi,
        permissions: permissions,
        timezoneService: FakeTimezoneService(),
      );

      localController.dispose();

      expect(localApi.closed, isTrue);
    });

    test(
      'open_application executes on device and speaks the native result',
      () async {
        controller.updateProfile(buildProfile());
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Opening it.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-1',
            action: 'open_application',
            arguments: {'app_name': 'YouTube'},
            description: 'Open YouTube.',
          ),
        );

        await controller.sendTextCommand('Open YouTube');

        expect(platform.calls, contains('openApplication'));
        expect(controller.turns.last.text, 'Opening YouTube.');
        expect(api.spokenTexts, contains('Opening YouTube.'));
        expect(controller.error, isNull);
      },
    );

    test('open_application reports a missing app conversationally', () async {
      platform.openApplicationError = const VoicePlatformException(
        'app_not_found',
        'I couldn\'t find an app named "FakeApp" on this device.',
      );
      controller.updateProfile(buildProfile());
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Opening it.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-1',
          action: 'open_application',
          arguments: {'app_name': 'FakeApp'},
          description: 'Open FakeApp.',
        ),
      );

      await controller.sendTextCommand('Open FakeApp');

      expect(controller.turns.last.text, contains('couldn\'t find an app'));
      expect(controller.error, isNull);
    });

    test('open_system_setting opens an allowlisted settings screen', () async {
      controller.updateProfile(buildProfile());
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Opening Wi-Fi.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-setting',
          action: 'open_system_setting',
          arguments: {'setting': 'wifi'},
          description: 'Open Wi-Fi settings.',
        ),
      );

      await controller.sendTextCommand('Open Wi-Fi settings');

      expect(platform.openedSettings, ['wifi']);
      expect(controller.turns.last.text, 'Opening Wi-Fi settings.');
    });

    test(
      'initiate_call asks for confirmation before opening the dialer',
      () async {
        platform.contacts = const [
          ContactCandidate(
            contactId: '1',
            name: 'Mom',
            number: '+91 98765 43210',
            label: 'Mobile',
          ),
        ];
        controller.updateProfile(buildProfile());
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Finding Mom.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-call',
            action: 'initiate_call',
            arguments: {'contact_name': 'Mom'},
            description: 'Find Mom and prepare a call.',
            requiresConfirmation: true,
          ),
        );

        await controller.sendTextCommand('Call Mom');

        expect(platform.contactQueries, ['Mom']);
        expect(platform.dialedNumbers, isEmpty);
        expect(
          controller.deviceConfirmation?.kind,
          AssistantController.DeviceConfirmationKind.call,
        );
        expect(controller.deviceConfirmation?.phoneNumber, '+91 98765 43210');
        expect(controller.turns.last.text, contains('Should I call?'));

        await controller.confirmDeviceConfirmation();

        expect(permissions.callRequests, 1);
        expect(platform.dialedNumbers, ['+91 98765 43210']);
        expect(controller.deviceConfirmation, isNull);
        expect(controller.turns.last.text, 'Calling Mom.');
      },
    );

    test(
      'phonetic contact match resolves a misheard name before confirmation',
      () async {
        platform.contacts = const [];
        platform.allContacts = const [
          ContactCandidate(
            contactId: '1',
            name: 'Steven',
            number: '+91 98765 43210',
            label: 'Mobile',
          ),
          ContactCandidate(
            contactId: '2',
            name: 'Priya',
            number: '+91 90000 00000',
            label: 'Mobile',
          ),
        ];
        controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Finding Stephen.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-call',
            action: 'initiate_call',
            arguments: {'contact_name': 'Stephen'},
            description: 'Find Stephen and prepare a call.',
            requiresConfirmation: true,
          ),
        );

        await controller.sendTextCommand('Call Stephen');

        expect(platform.calls, contains('listContacts'));
        expect(platform.calls, isNot(contains('searchContacts')));
        expect(controller.deviceConfirmation?.name, 'Steven');
        expect(controller.deviceConfirmation?.phoneNumber, '+91 98765 43210');
        expect(controller.turns.last.text, contains('Steven'));
      },
    );

    test('exact contact name wins over a phonetic neighbor', () async {
      platform.allContacts = const [
        ContactCandidate(contactId: '1', name: 'Steven', number: '1111111111'),
        ContactCandidate(contactId: '2', name: 'Stephen', number: '2222222222'),
      ];
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Finding Stephen.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-call',
          action: 'initiate_call',
          arguments: {'contact_name': 'Stephen'},
          description: 'Find Stephen and prepare a call.',
          requiresConfirmation: true,
        ),
      );

      await controller.sendTextCommand('Call Stephen');

      expect(controller.contactChoices, isNull);
      expect(controller.deviceConfirmation?.name, 'Stephen');
      expect(controller.deviceConfirmation?.phoneNumber, '2222222222');
    });

    test(
      'duplicate contact names are resolved before call confirmation',
      () async {
        platform.contacts = const [
          ContactCandidate(contactId: '1', name: 'Mom', number: '1111111111'),
          ContactCandidate(contactId: '2', name: 'Mom', number: '2222222222'),
        ];
        controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Finding Mom.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-call',
            action: 'initiate_call',
            arguments: {'contact_name': 'Mom'},
            description: 'Find Mom and prepare a call.',
            requiresConfirmation: true,
          ),
        );

        await controller.sendTextCommand('Call Mom');

        expect(controller.deviceConfirmation, isNull);
        expect(controller.contactChoices?.forCalling, isTrue);
        expect(controller.contactChoices?.contacts, hasLength(2));
        expect(
          controller.turns.last.text,
          contains('Which one should I call?'),
        );

        controller.selectContactForCall(platform.contacts[1]);

        expect(controller.contactChoices, isNull);
        expect(controller.deviceConfirmation?.phoneNumber, '2222222222');

        await controller.confirmDeviceConfirmation();

        expect(platform.dialedNumbers, ['2222222222']);
      },
    );

    test(
      'contacts permission is requested and denied calls do not search',
      () async {
        permissions.contactsGranted = false;
        controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Finding Mom.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-call',
            action: 'initiate_call',
            arguments: {'contact_name': 'Mom'},
            description: 'Find Mom and prepare a call.',
            requiresConfirmation: true,
          ),
        );

        await controller.sendTextCommand('Call Mom');

        expect(permissions.contactRequests, 1);
        expect(platform.calls, isNot(contains('searchContacts')));
        expect(controller.deviceConfirmation, isNull);
        expect(controller.turns.last.text, contains('Contacts permission'));
      },
    );

    test('legacy duplicate contact names fall back to native search', () async {
      platform.contacts = const [
        ContactCandidate(contactId: '1', name: 'Mom', number: '1111111111'),
        ContactCandidate(contactId: '2', name: 'Mom', number: '2222222222'),
      ];
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Finding Mom.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-call',
          action: 'initiate_call',
          arguments: {'contact_name': 'Mom'},
          description: 'Find Mom and prepare a call.',
          requiresConfirmation: true,
        ),
      );

      await controller.sendTextCommand('Call Mom');

      expect(platform.contactQueries, ['Mom']);
      expect(controller.contactChoices?.forCalling, isTrue);
      expect(controller.contactChoices?.contacts, hasLength(2));
    });

    test('missing contact is reported without opening the dialer', () async {
      platform.contacts = const [];
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Finding Mom.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-call',
          action: 'initiate_call',
          arguments: {'contact_name': 'Mom'},
          description: 'Find Mom and prepare a call.',
          requiresConfirmation: true,
        ),
      );

      await controller.sendTextCommand('Call Mom');

      expect(controller.deviceConfirmation, isNull);
      expect(controller.turns.last.text, contains("couldn't find a contact"));
      expect(platform.dialedNumbers, isEmpty);
    });

    test(
      'find_contact lists duplicate contacts without preparing a call',
      () async {
        platform.contacts = const [
          ContactCandidate(contactId: '1', name: 'Mom', number: '1111111111'),
          ContactCandidate(contactId: '2', name: 'Mom', number: '2222222222'),
        ];
        controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Looking up Mom.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-find',
            action: 'find_contact',
            arguments: {'contact_name': 'Mom'},
            description: 'Look up Mom in contacts.',
          ),
        );

        await controller.sendTextCommand('Find Mom');

        expect(controller.contactChoices?.forCalling, isFalse);
        expect(controller.contactChoices?.contacts, hasLength(2));
        expect(controller.deviceConfirmation, isNull);
        expect(
          controller.turns.last.text,
          contains('I found 2 contacts named Mom'),
        );

        controller.dismissContactChoices();
        expect(controller.contactChoices, isNull);
      },
    );

    test('on-device commands never fall back to the cloud voice API', () async {
      final localApi = FakeVoiceApi();
      final localController = AssistantController.VoiceAssistantController(
        platform: platform,
        api: localApi,
        permissions: permissions,
        timezoneService: FakeTimezoneService(),
        modelManager: LocalModelManager(specs: const []),
      );
      addTearDown(localController.dispose);
      localController.updateProfile(buildProfile());
      await localController.initialize();

      await localController.sendTextCommand('What can you do?');
      await pumpEventQueue();

      expect(localApi.chatCalls, isEmpty);
      expect(localApi.spokenTexts, isEmpty);
      expect(localController.error, contains('on-device language model'));
      expect(
        localController.phase,
        AssistantController.VoiceAssistantPhase.off,
      );
    });

    test(
      'capture events with the same native capture id are processed once',
      () async {
        final localController = AssistantController.VoiceAssistantController(
          platform: platform,
          api: api,
          permissions: permissions,
          timezoneService: FakeTimezoneService(),
          modelManager: LocalModelManager(specs: const []),
        );
        addTearDown(localController.dispose);
        localController.updateProfile(buildProfile());
        await localController.initialize();

        platform.emit(
          const VoiceAudioCapturedEvent(
            path: '',
            durationMs: 0,
            sampleRate: 16000,
            captureId: '7:3',
          ),
        );
        await pumpEventQueue();
        expect(
          localController.error,
          'The recording was not saved. Please try again.',
        );
        expect(platform.calls, contains('finishTurn'));

        platform.calls.clear();
        platform.emit(
          const VoiceAudioCapturedEvent(
            path: '',
            durationMs: 0,
            sampleRate: 16000,
            captureId: '7:3',
          ),
        );
        await pumpEventQueue();
        expect(platform.calls, isEmpty);

        // A new capture id is a new turn and is processed normally.
        platform.emit(
          const VoiceAudioCapturedEvent(
            path: '',
            durationMs: 0,
            sampleRate: 16000,
            captureId: '7:4',
          ),
        );
        await pumpEventQueue();
        expect(platform.calls, contains('finishTurn'));
      },
    );

    test(
      'audio captured after native transcribing state still starts the turn',
      () async {
        final localController = AssistantController.VoiceAssistantController(
          platform: platform,
          api: api,
          permissions: permissions,
          timezoneService: FakeTimezoneService(),
          modelManager: LocalModelManager(specs: const []),
        );
        addTearDown(localController.dispose);
        localController.updateProfile(buildProfile());
        await localController.initialize();

        // Android emits the runtime state change before the audioCaptured
        // event, which moves the controller phase to thinking/transcribing.
        platform.emit(
          const VoiceStateEvent(
            state: VoiceRuntimeState.thinking,
            continuous: false,
            pipelineState: LocalPipelineState.transcribing,
          ),
        );
        await pumpEventQueue();
        expect(
          localController.phase,
          AssistantController.VoiceAssistantPhase.thinking,
        );

        platform.emit(
          const VoiceAudioCapturedEvent(
            path: '',
            durationMs: 0,
            sampleRate: 16000,
            captureId: '8:1',
          ),
        );
        await pumpEventQueue();

        expect(
          localController.error,
          'The recording was not saved. Please try again.',
        );
        expect(platform.calls, contains('finishTurn'));
      },
    );

    test(
      'uninstall_application confirms locally then opens Android prompt',
      () async {
        platform.uninstallApp = const DeviceAppInfo(
          packageName: 'com.google.android.youtube',
          label: 'YouTube',
        );
        controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
        await controller.initialize();
        api.chatResult = const VoiceChatResult(
          reply: 'Preparing uninstall.',
          pendingDeviceAction: PendingDeviceAction(
            id: 'device-uninstall',
            action: 'uninstall_application',
            arguments: {'app_name': 'YouTube'},
            description: 'Prepare to uninstall YouTube.',
            requiresConfirmation: true,
          ),
        );

        await controller.sendTextCommand('Uninstall YouTube');

        expect(
          controller.deviceConfirmation?.kind,
          AssistantController.DeviceConfirmationKind.uninstall,
        );
        expect(
          controller.deviceConfirmation?.packageName,
          'com.google.android.youtube',
        );
        expect(platform.uninstalledPackages, isEmpty);
        expect(controller.turns.last.text, contains('Android will ask'));

        await controller.confirmDeviceConfirmation();

        expect(platform.uninstalledPackages, ['com.google.android.youtube']);
        expect(controller.deviceConfirmation, isNull);
        expect(
          controller.turns.last.text,
          contains('Android is asking you to confirm uninstalling YouTube.'),
        );
      },
    );

    test('uninstall of a system app is refused before confirmation', () async {
      platform.uninstallLookupError = const VoicePlatformException(
        'app_not_uninstallable',
        'YouTube is a system app and can\'t be uninstalled.',
      );
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Preparing uninstall.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-uninstall',
          action: 'uninstall_application',
          arguments: {'app_name': 'YouTube'},
          description: 'Prepare to uninstall YouTube.',
          requiresConfirmation: true,
        ),
      );

      await controller.sendTextCommand('Uninstall YouTube');

      expect(controller.deviceConfirmation, isNull);
      expect(controller.turns.last.text, contains('system app'));
      expect(platform.uninstalledPackages, isEmpty);
    });

    test('unknown device actions are rejected safely', () async {
      controller.updateProfile(buildProfile(voiceRepliesEnabled: false));
      await controller.initialize();
      api.chatResult = const VoiceChatResult(
        reply: 'Doing something.',
        pendingDeviceAction: PendingDeviceAction(
          id: 'device-unknown',
          action: 'delete_everything',
          arguments: {},
          description: 'Delete everything.',
        ),
      );

      await controller.sendTextCommand('Do something');

      expect(
        controller.turns.last.text,
        contains('not supported by this version'),
      );
      expect(platform.calls, isNot(contains('openApplication')));
      expect(platform.dialedNumbers, isEmpty);
    });
  });
}
