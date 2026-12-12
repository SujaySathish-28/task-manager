import 'package:material_ui/material_ui.dart';

import 'app_gate.dart';
import 'core/config/app_config.dart';
import 'core/theme/app_theme.dart';

class TaskflowApp extends StatelessWidget {
  const TaskflowApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: const AppGate(),
    );
  }
}
