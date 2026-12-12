import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/widgets/app_backdrop.dart';
import 'core/widgets/empty_state.dart';
import 'features/auth/presentation/auth_controller.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/presentation/signup_screen.dart';
import 'features/home/presentation/home_shell.dart';
import 'features/onboarding/presentation/assistant_profile_controller.dart';
import 'features/onboarding/presentation/onboarding_screen.dart';
import 'features/splash/presentation/splash_screen.dart';

class AppGate extends StatelessWidget {
  const AppGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final assistant = context.watch<AssistantProfileController>();

    if (auth.status == AuthStatus.initializing) {
      return const SplashScreen();
    }

    if (auth.status == AuthStatus.unauthenticated) {
      return const _AuthFlow();
    }

    final profile = assistant.profile;
    if (profile == null) {
      return _ProfileLoading(
        loading: assistant.loading,
        error: assistant.error,
        onRetry: () => assistant.load(force: true),
      );
    }
    if (!profile.onboardingCompleted) {
      return OnboardingScreen(profile: profile);
    }
    return const HomeShell();
  }
}

class _AuthFlow extends StatefulWidget {
  const _AuthFlow();

  @override
  State<_AuthFlow> createState() => _AuthFlowState();
}

class _AuthFlowState extends State<_AuthFlow> {
  bool _showSignup = false;

  void _setMode(bool showSignup) {
    final auth = context.read<AuthController>();
    if (auth.error != null) auth.clearError();
    setState(() => _showSignup = showSignup);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 240),
      child: _showSignup
          ? SignupScreen(
              key: const ValueKey('signup'),
              onSignIn: () => _setMode(false),
            )
          : LoginScreen(
              key: const ValueKey('login'),
              onCreateAccount: () => _setMode(true),
            ),
    );
  }
}

class _ProfileLoading extends StatelessWidget {
  const _ProfileLoading({
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  final bool loading;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (loading || error == null) {
      return const SplashScreen(message: 'Loading your assistant…');
    }
    return Scaffold(
      body: AppBackdrop(
        child: SafeArea(
          child: EmptyState(
            icon: Icons.cloud_off_rounded,
            title: 'Could not load your assistant',
            message: error!,
            action: FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ),
        ),
      ),
    );
  }
}
