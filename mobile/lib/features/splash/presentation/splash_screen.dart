import 'package:material_ui/material_ui.dart';

import '../../../core/config/app_config.dart';
import '../../../core/widgets/app_backdrop.dart';
import '../../../core/widgets/assistant_orb.dart';

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key, this.message = 'Preparing your workspace…'});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      body: AppBackdrop(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AssistantOrb(size: 112),
                const SizedBox(height: 30),
                Text(
                  AppConfig.appName,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.9,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 26),
                const SizedBox(
                  width: 120,
                  child: LinearProgressIndicator(minHeight: 4),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
