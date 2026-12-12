import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/user.dart';
import '../data/auth_repository.dart';

enum AuthStatus { initializing, unauthenticated, authenticated }

class AuthController extends ChangeNotifier {
  AuthController(this._repository);

  final AuthRepository _repository;

  AuthStatus _status = AuthStatus.initializing;
  User? _user;
  bool _submitting = false;
  String? _error;
  bool _disposed = false;

  AuthStatus get status => _status;
  User? get user => _user;
  bool get submitting => _submitting;
  String? get error => _error;

  Future<void> initialize() async {
    try {
      final user = await _repository.restoreSession();
      _user = user;
      _status = user == null
          ? AuthStatus.unauthenticated
          : AuthStatus.authenticated;
      _error = null;
    } on ApiException catch (error) {
      _status = AuthStatus.unauthenticated;
      _error = error.isNetworkError
          ? 'Could not restore your session. Check your connection and try signing in.'
          : error.message;
    } catch (_) {
      _status = AuthStatus.unauthenticated;
      _error = 'Could not restore your session. Please sign in again.';
    }
    _notify();
  }

  Future<bool> login({required String email, required String password}) async {
    return _submit(() => _repository.login(email: email, password: password));
  }

  Future<bool> signup({
    required String name,
    required String email,
    required String password,
  }) async {
    return _submit(
      () => _repository.signup(name: name, email: email, password: password),
    );
  }

  Future<bool> _submit(Future<AuthSession> Function() request) async {
    if (_submitting) return false;
    _submitting = true;
    _error = null;
    _notify();
    try {
      final session = await request();
      _user = session.user;
      _status = AuthStatus.authenticated;
      return true;
    } on ApiException catch (error) {
      _error = error.message;
      return false;
    } catch (_) {
      _error = 'Something went wrong. Please try again.';
      return false;
    } finally {
      _submitting = false;
      _notify();
    }
  }

  Future<void> logout() async {
    try {
      await _repository.logout();
    } finally {
      _user = null;
      _status = AuthStatus.unauthenticated;
      _error = null;
      _notify();
    }
  }

  Future<void> handleUnauthorized() async {
    if (_status != AuthStatus.authenticated) return;
    await _repository.clearLocalSession();
    _user = null;
    _status = AuthStatus.unauthenticated;
    _error = 'Your session expired. Please sign in again.';
    _notify();
  }

  void clearError() {
    if (_error == null) return;
    _error = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
