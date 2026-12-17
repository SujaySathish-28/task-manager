import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/user.dart';
import '../../../core/offline/offline_store.dart';
import '../data/auth_repository.dart';

enum AuthStatus { initializing, unauthenticated, authenticated }

class AuthController extends ChangeNotifier {
  AuthController(this._repository, {OfflineStore? offlineStore})
    : _offlineStore = offlineStore;

  static const String _offlineSessionKey = 'offline_session';
  static const User _offlineUser = User(
    id: 'offline-local',
    name: 'Offline User',
    email: 'offline@local',
  );

  final AuthRepository _repository;
  final OfflineStore? _offlineStore;

  AuthStatus _status = AuthStatus.initializing;
  User? _user;
  bool _submitting = false;
  bool _offlineMode = false;
  String? _error;
  bool _disposed = false;

  AuthStatus get status => _status;
  User? get user => _user;
  bool get submitting => _submitting;
  bool get isOfflineMode => _offlineMode;
  String? get error => _error;

  Future<void> initialize() async {
    try {
      final user = await _repository.restoreSession();
      if (user != null) {
        _user = user;
        _offlineMode = false;
        _status = AuthStatus.authenticated;
        _error = null;
      } else if (await _restoreOfflineSession()) {
        _status = AuthStatus.authenticated;
        _error = null;
      } else {
        _status = AuthStatus.unauthenticated;
        _error = null;
      }
    } on ApiException catch (error) {
      if (await _restoreOfflineSession()) {
        _status = AuthStatus.authenticated;
        _error = null;
      } else {
        _status = AuthStatus.unauthenticated;
        _error = error.isNetworkError
            ? 'Could not restore your session. Check your connection and try signing in.'
            : error.message;
      }
    } catch (_) {
      if (await _restoreOfflineSession()) {
        _status = AuthStatus.authenticated;
        _error = null;
      } else {
        _status = AuthStatus.unauthenticated;
        _error = 'Could not restore your session. Please sign in again.';
      }
    }
    _notify();
  }

  Future<void> enterOfflineMode() async {
    if (_submitting) return;
    _submitting = true;
    _error = null;
    _notify();
    try {
      _user = _offlineUser;
      _offlineMode = true;
      _status = AuthStatus.authenticated;
      await _persistOfflineSession();
    } finally {
      _submitting = false;
      _notify();
    }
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
      _offlineMode = false;
      _status = AuthStatus.authenticated;
      await _clearOfflineSession();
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
      await _clearOfflineSession();
      _offlineMode = false;
      _user = null;
      _status = AuthStatus.unauthenticated;
      _error = null;
      _notify();
    }
  }

  Future<void> handleUnauthorized() async {
    if (_offlineMode) return;
    if (_status != AuthStatus.authenticated) return;
    await _repository.clearLocalSession();
    _user = null;
    _status = AuthStatus.unauthenticated;
    _error = 'Your session expired. Please sign in again.';
    _notify();
  }

  Future<bool> _restoreOfflineSession() async {
    final store = _offlineStore;
    if (store == null) return false;
    try {
      final data = await store.read();
      final raw = data[_offlineSessionKey];
      if (raw is! Map || raw['active'] != true) return false;
      final userJson = raw['user'];
      final user = userJson is Map
          ? User.fromJson(Map<String, dynamic>.from(userJson))
          : _offlineUser;
      if (user.id.isEmpty) return false;
      _user = user.id == _offlineUser.id ? _offlineUser : user;
      _offlineMode = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _persistOfflineSession() async {
    final store = _offlineStore;
    if (store == null) return;
    try {
      await store.update((data) {
        data[_offlineSessionKey] = {
          'active': true,
          'user': {
            'id': _offlineUser.id,
            'name': _offlineUser.name,
            'email': _offlineUser.email,
          },
        };
      });
    } catch (_) {
      // The in-memory offline session still works if storage is unavailable.
    }
  }

  Future<void> _clearOfflineSession() async {
    final store = _offlineStore;
    if (store == null) return;
    try {
      await store.update((data) {
        data.remove(_offlineSessionKey);
      });
    } catch (_) {
      // Best effort; the next successful login or logout can retry.
    }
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
