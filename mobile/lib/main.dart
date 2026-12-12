import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/config/app_config.dart';
import 'core/network/api_client.dart';
import 'core/notifications/notification_service.dart';
import 'core/storage/secure_token_store.dart';
import 'features/alarms/data/alarm_repository.dart';
import 'features/alarms/presentation/alarm_controller.dart';
import 'features/assistant/data/voice_api.dart';
import 'features/assistant/data/voice_platform.dart';
import 'features/assistant/presentation/voice_assistant_controller.dart';
import 'features/auth/data/auth_repository.dart';
import 'features/auth/presentation/auth_controller.dart';
import 'features/dashboard/data/dashboard_repository.dart';
import 'features/onboarding/data/assistant_repository.dart';
import 'features/onboarding/presentation/assistant_profile_controller.dart';
import 'features/reminders/data/reminder_repository.dart';
import 'features/reminders/presentation/reminder_controller.dart';
import 'features/tasks/data/task_repository.dart';
import 'features/tasks/presentation/task_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TaskflowBootstrap());
}

class TaskflowBootstrap extends StatefulWidget {
  const TaskflowBootstrap({super.key});

  @override
  State<TaskflowBootstrap> createState() => _TaskflowBootstrapState();
}

class _TaskflowBootstrapState extends State<TaskflowBootstrap> {
  late final TokenStore _tokenStore;
  late final ApiClient _apiClient;
  late final AuthController _authController;
  late final AssistantProfileController _assistantProfileController;
  late final TaskController _taskController;
  late final ReminderController _reminderController;
  late final AlarmController _alarmController;
  late final DashboardRepository _dashboardRepository;
  late final NotificationService _notificationService;
  late final HttpVoiceApi _voiceApi;
  late final VoiceAssistantController _voiceController;

  @override
  void initState() {
    super.initState();
    _tokenStore = SecureTokenStore();
    _notificationService = NotificationService();
    _apiClient = ApiClient(
      baseUrl: AppConfig.apiBaseUrl,
      tokenProvider: _tokenStore.read,
    );
    _authController = AuthController(
      HttpAuthRepository(_apiClient, _tokenStore),
    );
    _assistantProfileController = AssistantProfileController(
      HttpAssistantRepository(_apiClient),
      _authController,
    );
    _taskController = TaskController(HttpTaskRepository(_apiClient));
    _reminderController = ReminderController(HttpReminderRepository(_apiClient), _notificationService);
    _alarmController = AlarmController(LocalAlarmRepository(_notificationService));
    _dashboardRepository = HttpDashboardRepository(_apiClient);

    _voiceApi = HttpVoiceApi(
      baseUrl: AppConfig.voiceApiUrl,
      tokenProvider: _tokenStore.read,
    );
    _voiceController = VoiceAssistantController(
      platform: MethodChannelVoicePlatform(),
      api: _voiceApi,
      permissions: PermissionHandlerVoicePermissions(),
    );
    _voiceApi.onUnauthorized = () {
      unawaited(_authController.handleUnauthorized());
    };

    _apiClient.onUnauthorized = _authController.handleUnauthorized;
    _authController.addListener(_handleAuthChanged);
    _assistantProfileController.addListener(_handleAssistantProfileChanged);
    _authController.initialize();
    _voiceController.initialize();
    _voiceController.updateProfile(_assistantProfileController.profile);
    _notificationService.initialize();
    _alarmController.load();
  }

  void _handleAuthChanged() {
    if (_authController.status == AuthStatus.unauthenticated) {
      _taskController.reset();
      _reminderController.reset();
      unawaited(_voiceController.reset());
    } else if (_authController.status == AuthStatus.authenticated) {
      _reminderController.load(force: true);
      _alarmController.load(force: true);
      unawaited(_voiceController.initialize());
      _voiceController.updateProfile(_assistantProfileController.profile);
    }
  }

  void _handleAssistantProfileChanged() {
    _voiceController.updateProfile(_assistantProfileController.profile);
  }

  @override
  void dispose() {
    _authController.removeListener(_handleAuthChanged);
    _assistantProfileController.removeListener(_handleAssistantProfileChanged);
    _voiceController.dispose();
    _assistantProfileController.dispose();
    _taskController.dispose();
    _reminderController.dispose();
    _alarmController.dispose();
    _authController.dispose();
    _apiClient.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<NotificationService>.value(value: _notificationService),
        ChangeNotifierProvider<AuthController>.value(value: _authController),
        ChangeNotifierProvider<AssistantProfileController>.value(
          value: _assistantProfileController,
        ),
        ChangeNotifierProvider<VoiceAssistantController>.value(
          value: _voiceController,
        ),
        ChangeNotifierProvider<TaskController>.value(value: _taskController),
        ChangeNotifierProvider<ReminderController>.value(value: _reminderController),
        ChangeNotifierProvider<AlarmController>.value(value: _alarmController),
        Provider<DashboardRepository>.value(value: _dashboardRepository),
      ],
      child: const TaskflowApp(),
    );
  }
}
