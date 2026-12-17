import 'package:flutter/foundation.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/models/assistant_profile.dart';
import '../../../core/offline/offline_store.dart';
import '../../../core/utils/wake_word_profiles.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/assistant_repository.dart';

class AssistantProfileController extends ChangeNotifier {
  AssistantProfileController(
    this._repository,
    this._authController, {
    OfflineStore? offlineStore,
  }) : _offlineStore = offlineStore {
    _lastStatus = _authController.status;
    _authController.addListener(_handleAuthChanged);
    if (_authController.status == AuthStatus.authenticated) {
      load();
    }
  }

  static const String _profileKey = 'assistant_profile';

  final AssistantRepository _repository;
  final AuthController _authController;
  final OfflineStore? _offlineStore;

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
    if (_profile != null &&
        !force &&
        !_authController.isOfflineMode) {
      return;
    }
    _loading = true;
    _error = null;
    _notify();
    try {
      if (_authController.isOfflineMode) {
        _profile = await _loadCachedProfile() ?? _defaultOfflineProfile();
        _error = null;
      } else {
        try {
          final fetched = await _repository.fetchProfile();
          _profile = fetched;
          _error = null;
          await _persistProfile(fetched);
        } on ApiException catch (error) {
          final cached = await _loadCachedProfile();
          if (cached != null) {
            _profile = cached;
            _error = null;
          } else {
            _profile = null;
            _error = error.message;
          }
        } catch (_) {
          final cached = await _loadCachedProfile();
          if (cached != null) {
            _profile = cached;
            _error = null;
          } else {
            _profile = null;
            _error = 'Could not load your assistant settings.';
          }
        }
      }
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
      if (_authController.isOfflineMode) {
        final current =
            _profile ??
            await _loadCachedProfile() ??
            _defaultOfflineProfile();
        final updated = _applyChanges(current, changes);
        _profile = updated;
        await _persistProfile(updated);
        return true;
      }
      try {
        final updated = await _repository.updateProfile(changes);
        _profile = updated;
        await _persistProfile(updated);
        return true;
      } on ApiException catch (error) {
        final current = _profile ?? await _loadCachedProfile();
        if (current != null && error.isNetworkError) {
          final updated = _applyChanges(current, changes);
          _profile = updated;
          await _persistProfile(updated);
          return true;
        }
        _error = error.message;
        return false;
      }
    } catch (_) {
      _error = 'Could not save your assistant settings.';
      return false;
    } finally {
      _saving = false;
      _notify();
    }
  }

  AssistantProfile _applyChanges(
    AssistantProfile current,
    Map<String, dynamic> changes,
  ) {
    final wakeWord = changes['wakeWordProfile'];
    final wakeWords = changes['supportedWakeWords'];
    final notifications = changes['notificationPreferences'];
    return AssistantProfile(
      displayName:
          changes['displayName']?.toString().trim().isNotEmpty == true
          ? changes['displayName'].toString().trim()
          : current.displayName,
      wakeWordProfile: wakeWord == null
          ? current.wakeWordProfile
          : normalizeWakeWordProfile(wakeWord.toString()),
      supportedWakeWords: wakeWords is List
          ? wakeWords.map((value) => value.toString()).toList(growable: false)
          : current.supportedWakeWords,
      voiceEnabled: changes['voiceEnabled'] as bool? ?? current.voiceEnabled,
      voiceRepliesEnabled:
          changes['voiceRepliesEnabled'] as bool? ??
          current.voiceRepliesEnabled,
      voiceLanguage: changes['voiceLanguage']?.toString().trim().isNotEmpty ==
              true
          ? changes['voiceLanguage'].toString().trim()
          : current.voiceLanguage,
      notificationPreferences: notifications is Map
          ? NotificationPreferences.fromJson(
              Map<String, dynamic>.from(notifications),
            )
          : current.notificationPreferences,
      onboardingCompleted:
          changes['onboardingCompleted'] as bool? ??
          current.onboardingCompleted,
    );
  }

  AssistantProfile _defaultOfflineProfile() {
    return const AssistantProfile(
      displayName: 'Magnus',
      wakeWordProfile: 'jarvis',
      supportedWakeWords: ['jarvis'],
      voiceEnabled: true,
      voiceRepliesEnabled: true,
      voiceLanguage: 'en',
      notificationPreferences: NotificationPreferences(),
      onboardingCompleted: true,
    );
  }

  Future<AssistantProfile?> _loadCachedProfile() async {
    final store = _offlineStore;
    if (store == null) return null;
    try {
      final data = await store.read();
      final raw = data[_profileKey];
      if (raw is Map) {
        return AssistantProfile.fromJson(Map<String, dynamic>.from(raw));
      }
    } catch (_) {
      // Fall back to defaults for offline mode.
    }
    return null;
  }

  Future<void> _persistProfile(AssistantProfile profile) async {
    final store = _offlineStore;
    if (store == null) return;
    try {
      await store.update((data) {
        data[_profileKey] = {
          'displayName': profile.displayName,
          'wakeWordProfile': profile.wakeWordProfile,
          'supportedWakeWords': profile.supportedWakeWords,
          'voiceEnabled': profile.voiceEnabled,
          'voiceRepliesEnabled': profile.voiceRepliesEnabled,
          'voiceLanguage': profile.voiceLanguage,
          'notificationPreferences': profile.notificationPreferences.toJson(),
          'onboardingCompleted': profile.onboardingCompleted,
        };
      });
    } catch (_) {
      // Profile caching is best effort.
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
