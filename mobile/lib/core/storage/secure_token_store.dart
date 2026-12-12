import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Persists the opaque mobile session token in Android Keystore-backed secure
/// storage. The token is never written to SharedPreferences, logs, or files.
abstract interface class TokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> clear();
}

class SecureTokenStore implements TokenStore {
  SecureTokenStore([FlutterSecureStorage? storage])
    : _storage =
          storage ?? const FlutterSecureStorage(aOptions: AndroidOptions());

  static const String _sessionKey = 'taskflow.mobile.session_token';

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read() => _storage.read(key: _sessionKey);

  @override
  Future<void> write(String token) =>
      _storage.write(key: _sessionKey, value: token);

  @override
  Future<void> clear() => _storage.delete(key: _sessionKey);
}
