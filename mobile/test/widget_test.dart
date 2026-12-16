import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:taskflow_mobile/core/config/server_config.dart';
import 'package:taskflow_mobile/core/models/task_item.dart';
import 'package:taskflow_mobile/core/theme/app_theme.dart';
import 'package:taskflow_mobile/features/auth/presentation/auth_controller.dart';
import 'package:taskflow_mobile/features/auth/presentation/login_screen.dart';
import 'package:taskflow_mobile/features/tasks/presentation/widgets/task_tile.dart';

import 'support/fakes.dart';

void main() {
  testWidgets('login screen validates required fields', (tester) async {
    final controller = AuthController(FakeAuthRepository());
    final serverConfig = ServerConfig(
      initialBaseUrl: 'http://127.0.0.1:5000/api',
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: controller),
          ChangeNotifierProvider<ServerConfig>.value(value: serverConfig),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: LoginScreen(onCreateAccount: () {}),
        ),
      ),
    );

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pump();

    expect(find.text('Email is required.'), findsOneWidget);
    expect(find.text('Password is required.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    serverConfig.dispose();
  });

  testWidgets('task tile renders metadata and reports completion', (
    tester,
  ) async {
    bool? toggled;
    final task = TaskItem(
      id: 'task-1',
      title: 'Ship release',
      description: 'Cut the 1.0 build',
      priority: TaskPriority.high,
      status: TaskStatus.pending,
      dueDateTime: DateTime.now().add(const Duration(days: 1)),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: TaskTile(
            task: task,
            onToggleCompleted: (value) => toggled = value,
          ),
        ),
      ),
    );

    expect(find.text('Ship release'), findsOneWidget);
    expect(find.text('Cut the 1.0 build'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);

    await tester.tap(find.byTooltip('Complete task'));
    expect(toggled, isTrue);
  });
}
