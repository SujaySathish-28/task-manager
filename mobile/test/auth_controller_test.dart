import 'package:flutter_test/flutter_test.dart';
import 'package:taskflow_mobile/core/errors/api_exception.dart';
import 'package:taskflow_mobile/core/models/user.dart';
import 'package:taskflow_mobile/features/auth/presentation/auth_controller.dart';

import 'support/fakes.dart';

void main() {
  group('AuthController', () {
    test('initialize restores an authenticated session', () async {
      final repository = FakeAuthRepository(
        restoredUser: const User(
          id: 'user-1',
          name: 'Ada Lovelace',
          email: 'ada@example.com',
        ),
      );
      final controller = AuthController(repository);

      await controller.initialize();

      expect(controller.status, AuthStatus.authenticated);
      expect(controller.user?.name, 'Ada Lovelace');
      expect(controller.error, isNull);
      controller.dispose();
    });

    test('initialize without a session stays unauthenticated', () async {
      final controller = AuthController(FakeAuthRepository());

      await controller.initialize();

      expect(controller.status, AuthStatus.unauthenticated);
      expect(controller.user, isNull);
      controller.dispose();
    });

    test('failed login exposes a safe message', () async {
      final controller = AuthController(
        FakeAuthRepository(
          loginError: const ApiException(
            'Invalid email or password.',
            statusCode: 401,
          ),
        ),
      );
      await controller.initialize();

      final ok = await controller.login(
        email: 'ada@example.com',
        password: 'wrong-password',
      );

      expect(ok, isFalse);
      expect(controller.status, AuthStatus.unauthenticated);
      expect(controller.error, 'Invalid email or password.');
      controller.dispose();
    });

    test('successful login stores the user', () async {
      final controller = AuthController(FakeAuthRepository());

      final ok = await controller.login(
        email: 'ada@example.com',
        password: 'correct-password',
      );

      expect(ok, isTrue);
      expect(controller.status, AuthStatus.authenticated);
      expect(controller.user?.email, 'ada@example.com');
      controller.dispose();
    });

    test('handleUnauthorized clears the local session', () async {
      final repository = FakeAuthRepository();
      final controller = AuthController(repository);
      await controller.login(
        email: 'ada@example.com',
        password: 'correct-password',
      );

      await controller.handleUnauthorized();

      expect(repository.clearCalls, 1);
      expect(controller.status, AuthStatus.unauthenticated);
      expect(controller.user, isNull);
      expect(controller.error, contains('expired'));
      controller.dispose();
    });

    test('logout signs out even after a successful session', () async {
      final repository = FakeAuthRepository();
      final controller = AuthController(repository);
      await controller.login(
        email: 'ada@example.com',
        password: 'correct-password',
      );

      await controller.logout();

      expect(repository.logoutCalls, 1);
      expect(controller.status, AuthStatus.unauthenticated);
      expect(controller.user, isNull);
      controller.dispose();
    });
  });
}
