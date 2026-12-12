import '../../../core/errors/api_exception.dart';
import '../../../core/models/user.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/response_data.dart';
import '../../../core/storage/secure_token_store.dart';

class AuthSession {
  const AuthSession({required this.user, required this.token});

  final User user;
  final String token;
}

abstract interface class AuthRepository {
  Future<AuthSession> login({required String email, required String password});
  Future<AuthSession> signup({
    required String name,
    required String email,
    required String password,
  });
  Future<User?> restoreSession();
  Future<void> logout();
  Future<void> clearLocalSession();
}

class HttpAuthRepository implements AuthRepository {
  HttpAuthRepository(this._api, this._tokenStore);

  final ApiClient _api;
  final TokenStore _tokenStore;

  @override
  Future<AuthSession> login({
    required String email,
    required String password,
  }) async {
    final payload = await _api.post(
      '/auth/mobile/login',
      body: {'email': email.trim(), 'password': password},
    );
    return _sessionFrom(payload);
  }

  @override
  Future<AuthSession> signup({
    required String name,
    required String email,
    required String password,
  }) async {
    final payload = await _api.post(
      '/auth/mobile/signup',
      body: {
        'name': name.trim(),
        'email': email.trim(),
        'password': password,
        'confirmPassword': password,
      },
    );
    return _sessionFrom(payload);
  }

  @override
  Future<User?> restoreSession() async {
    final token = await _tokenStore.read();
    if (token == null || token.isEmpty) return null;
    try {
      final payload = await _api.get('/auth/me');
      final userJson = responseData(payload)['user'];
      if (userJson is! Map) {
        await _tokenStore.clear();
        return null;
      }
      return User.fromJson(Map<String, dynamic>.from(userJson));
    } on ApiException catch (error) {
      if (error.isUnauthorized) {
        await _tokenStore.clear();
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<void> logout() async {
    try {
      await _api.post('/auth/mobile/logout');
    } on ApiException {
      // The local session is cleared regardless; a failed network call must
      // never keep the user signed in on the device.
    } finally {
      await _tokenStore.clear();
    }
  }

  @override
  Future<void> clearLocalSession() => _tokenStore.clear();

  Future<AuthSession> _sessionFrom(Map<String, dynamic> payload) async {
    final data = responseData(payload);
    final token = data['token']?.toString() ?? '';
    final userJson = data['user'];
    if (token.isEmpty || userJson is! Map) {
      throw const ApiException('The server returned an invalid session.');
    }
    await _tokenStore.write(token);
    return AuthSession(
      user: User.fromJson(Map<String, dynamic>.from(userJson)),
      token: token,
    );
  }
}
