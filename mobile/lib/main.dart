import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/config/app_config.dart';
import 'core/config/server_config.dart';
import 'core/network/api_client.dart';
import 'core/notifications/notification_service.dart';
import 'core/offline/offline_sync_service.dart';
import 'core/offline/offline_store.dart';
import 'core/storage/secure_token_store.dart';
import 'features/alarms/data/alarm_repository.dart';
import 'features/alarms/presentation/alarm_controller.dart';
import 'features/assistant/data/local_model_manager.dart';
import 'features/assistant/data/voice_api.dart';
import 'features/assistant/data/voice_platform.dart';
import 'features/assistant/presentation/voice_assistant_controller.dart';
import 'features/auth/data/auth_repository.dart';
import 'features/auth/presentation/auth_controller.dart';
import 'features/dashboard/data/dashboard_repository.dart';
import 'features/onboarding/data/assistant_repository.dart';
import 'features/onboarding/presentation/assistant_profile_controller.dart';
import 'features/reminders/data/offline_reminder_repository.dart';
import 'features/reminders/data/reminder_repository.dart';
import 'features/reminders/presentation/reminder_controller.dart';
import 'features/tasks/data/offline_task_repository.dart';
import 'features/tasks/data/task_repository.dart';
import 'features/tasks/presentation/task_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final initialBaseUrl = await ServerConfig.loadSavedBaseUrl();
  runApp(TaskflowBootstrap(initialApiBaseUrl: initialBaseUrl));
}

class TaskflowBootstrap extends StatefulWidget {
  const TaskflowBootstrap({
    super.key,
    this.initialApiBaseUrl = AppConfig.apiBaseUrl,
  });

  final String initialApiBaseUrl;

  @override
  State<TaskflowBootstrap> createState() => _TaskflowBootstrapState();
}

class _TaskflowBootstrapState extends State<TaskflowBootstrap> {
  late final TokenStore _tokenStore;
  late final ServerConfig _serverConfig;
  late final ApiClient _apiClient;
  late final AuthController _authController;
  late final AssistantProfileController _assistantProfileController;
  late final OfflineTaskRepository _taskRepository;
  late final OfflineReminderRepository _reminderRepository;
  late final TaskController _taskController;
  late final ReminderController _reminderController;
  late final AlarmController _alarmController;
  late final DashboardRepository _dashboardRepository;
  late final NotificationService _notificationService;
  late final HttpVoiceApi _voiceApi;
  late final VoiceAssistantController _voiceController;
  late final OfflineStore _offlineStore;
  late final OfflineSyncService _offlineSync;
  late final LocalModelManager _localModelManager;

  @override
  void initState() {
    super.initState();
    _tokenStore = SecureTokenStore();
    _notificationService = NotificationService();
    _offlineStore = OfflineStore();
    _offlineSync = OfflineSyncService();
    _localModelManager = LocalModelManager();
    _serverConfig = ServerConfig(initialBaseUrl: widget.initialApiBaseUrl);
    _apiClient = ApiClient(
      baseUrl: _serverConfig.apiBaseUrl,
      tokenProvider: _tokenStore.read,
    );
    _serverConfig.addListener(_handleServerConfigChanged);
    _authController = AuthController(
      HttpAuthRepository(_apiClient, _tokenStore),
      offlineStore: _offlineStore,
    );
    _assistantProfileController = AssistantProfileController(
      HttpAssistantRepository(_apiClient),
      _authController,
      offlineStore: _offlineStore,
    );
    _taskRepository = OfflineTaskRepository(
      remote: HttpTaskRepository(_apiClient),
      store: _offlineStore,
      sync: _offlineSync,
    );
    _reminderRepository = OfflineReminderRepository(
      remote: HttpReminderRepository(_apiClient),
      store: _offlineStore,
      sync: _offlineSync,
    );
    _taskController = TaskController(
      _taskRepository,
      notifications: _notificationService,
    );
    _reminderController = ReminderController(
      _reminderRepository,
      _notificationService,
    );
    _alarmController = AlarmController(LocalAlarmRepository(_notificationService));
    _dashboardRepository = HttpDashboardRepository(_apiClient);

    _voiceApi = HttpVoiceApi(
      baseUrl: _deriveVoiceApiUrl(_serverConfig.apiBaseUrl),
      tokenProvider: _tokenStore.read,
    );
    _voiceController = VoiceAssistantController(
      platform: MethodChannelVoicePlatform(),
      api: _voiceApi,
      permissions: PermissionHandlerVoicePermissions(),
      modelManager: _localModelManager,
    )..refreshModelStatus()..attachOfflineSync(_offlineSync);

    _voiceApi.onUnauthorized = () {
      unawaited(_authController.handleUnauthorized());
    };

    _apiClient.onUnauthorized = _authController.handleUnauthorized;
    _authController.addListener(_handleAuthChanged);
    _assistantProfileController.addListener(_handleAssistantProfileChanged);
    _authController.initialize();
    _voiceController.initialize();
    _voiceController.updateProfile(_assistantProfileController.profile);
    unawaited(_bootstrapNotifications());
    _alarmController.load();
  }

  Future<void> _bootstrapNotifications() async {
    try {
      await _notificationService.initialize(apiBaseUrl: _serverConfig.apiBaseUrl);
      await _notificationService.rescheduleAllAlarms();
    } catch (_) {
      // Notification setup is best effort and must not block app startup.
    }
  }

  Future<void> _replayOfflineChanges() async {
    try {
      final data = await _offlineStore.read();
      final hasQueued = ['tasks', 'reminders'].any(
        (key) => offlineSectionQueue(offlineSection(data, key)).isNotEmpty,
      );
      if (!hasQueued) return;
      final synced = await _offlineSync.syncAll();
      if (!synced) return;
      await _taskController.load(showLoading: false);
      await _reminderController.load(force: true);
      try {
        final tasks = await _taskRepository.fetchTasks();
        await _notificationService.syncTasks(tasks.tasks);
        await _notificationService.syncReminders(_reminderController.items);
      } catch (_) {
        // Synced data is authoritative even if rescheduling fails.
      }
    } catch (_) {
      // Offline queues stay saved until the next online attempt.
    }
  }

  void _handleAuthChanged() {
    if (_authController.status == AuthStatus.unauthenticated) {
      _taskController.reset();
      _reminderController.reset();
      unawaited(_voiceController.reset());
    } else if (_authController.status == AuthStatus.authenticated) {
      final loads = Future.wait<void>([
        _taskController.load(),
        _reminderController.load(force: true),
        _alarmController.load(force: true),
      ]);
      unawaited(loads.then((_) => _replayOfflineChanges()));
      unawaited(_voiceController.initialize());
      _voiceController.updateProfile(_assistantProfileController.profile);
    }
  }

  void _handleServerConfigChanged() {
    _apiClient.updateBaseUrl(_serverConfig.apiBaseUrl);
    _voiceApi.updateBaseUrl(_deriveVoiceApiUrl(_serverConfig.apiBaseUrl));
    unawaited(_notificationService.updateApiBaseUrl(_serverConfig.apiBaseUrl));
  }

  String _deriveVoiceApiUrl(String apiBaseUrl) {
    final uri = Uri.tryParse(apiBaseUrl);
    if (uri != null && uri.host.isNotEmpty && uri.port == 5000) {
      return uri
          .replace(port: 8001, path: '', query: null, fragment: null)
          .toString();
    }
    return AppConfig.voiceApiUrl;
  }

  void _handleAssistantProfileChanged() {
    _voiceController.updateProfile(_assistantProfileController.profile);
  }

  @override
  void dispose() {
    _authController.removeListener(_handleAuthChanged);
    _assistantProfileController.removeListener(_handleAssistantProfileChanged);
    _serverConfig.removeListener(_handleServerConfigChanged);
    _voiceController.dispose();
    _localModelManager.dispose();
    _assistantProfileController.dispose();
    _taskController.dispose();
    _reminderController.dispose();
    _taskRepository.dispose();
    _reminderRepository.dispose();
    _alarmController.dispose();
    _authController.dispose();
    _serverConfig.dispose();
    _apiClient.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<NotificationService>.value(value: _notificationService),
        ChangeNotifierProvider<ServerConfig>.value(value: _serverConfig),
        ChangeNotifierProvider<AuthController>.value(value: _authController),
        ChangeNotifierProvider<AssistantProfileController>.value(
          value: _assistantProfileController,
        ),
        ChangeNotifierProvider<VoiceAssistantController>.value(
          value: _voiceController,
        ),
        ChangeNotifierProvider<LocalModelManager>.value(
          value: _localModelManager,
        ),
        ChangeNotifierProvider<TaskController>.value(value: _taskController),
        ChangeNotifierProvider<ReminderController>.value(value: _reminderController),
        ChangeNotifierProvider<AlarmController>.value(value: _alarmController),
        Provider<DashboardRepository>.value(value: _dashboardRepository),
        ChangeNotifierProvider<OfflineSyncService>.value(value: _offlineSync),
        Provider<OfflineStore>.value(value: _offlineStore),
      ],
      child: const TaskflowApp(),
    );
  }
}
