import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/assistant_profile.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/assistant_repository.dart';

class AssistantProfileController extends ChangeNotifier {
  AssistantProfileController(this._repository, this._authController) {
    _lastStatus = _authController.status;
    _authController.addListener(_handleAuthChanged);
    if (_authController.status == AuthStatus.authenticated) {
      load();
    }
  }

  final AssistantRepository _repository;
  final AuthController _authController;

  AssistantProfile? _profile;
  bool _loading = false;
  bool _saving = false;
  String? _error;
  AuthStatus? _lastStatus;
  bool _disposed = false;

  AssistantProfile? get profile => _profile;
  bool get loading => _loading;
  bool get saving => _saving;
  String? get error => _error;

  void _handleAuthChanged() {
    final status = _authController.status;
    if (status == _lastStatus) return;
    _lastStatus = status;
    if (status == AuthStatus.authenticated) {
      load(force: true);
    } else if (status == AuthStatus.unauthenticated) {
      _profile = null;
      _error = null;
      _loading = false;
      _saving = false;
      _notify();
    }
  }

  Future<void> load({bool force = false}) async {
    if (_loading) return;
    if (_profile != null && !force) return;
    _loading = true;
    _error = null;
    _notify();
    try {
      _profile = await _repository.fetchProfile();
    } on ApiException catch (error) {
      _error = error.message;
    } catch (_) {
      _error = 'Could not load your assistant settings.';
    } finally {
      _loading = false;
      _notify();
    }
  }

  Future<bool> update(Map<String, dynamic> changes) async {
    if (_saving) return false;
    _saving = true;
    _error = null;
    _notify();
    try {
      _profile = await _repository.updateProfile(changes);
      return true;
    } on ApiException catch (error) {
      _error = error.message;
      return false;
    } catch (_) {
      _error = 'Could not save your assistant settings.';
      return false;
    } finally {
      _saving = false;
      _notify();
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
    _authController.removeListener(_handleAuthChanged);
    super.dispose();
  }
}
