import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskflow_mobile/core/config/app_config.dart';
import 'package:taskflow_mobile/core/config/server_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('normalizes server URL input', () {
    expect(
      normalizeApiBaseUrl(' 192.168.1.20:5000/api/ '),
      'http://192.168.1.20:5000/api',
    );
    expect(isValidApiBaseUrl('http://192.168.1.20:5000/api'), isTrue);
    expect(isValidApiBaseUrl('https://api.example.com/api'), isTrue);
    expect(isValidApiBaseUrl('ftp://example.com'), isFalse);
    expect(isValidApiBaseUrl('http:///api'), isFalse);
  });

  test('saves and reloads a custom base URL', () async {
    final config = ServerConfig(initialBaseUrl: 'http://10.0.2.2:5000/api');

    expect(
      await config.setApiBaseUrl('http://192.168.1.20:5000/api/'),
      isTrue,
    );
    expect(config.apiBaseUrl, 'http://192.168.1.20:5000/api');
    expect(
      await ServerConfig.loadSavedBaseUrl(),
      'http://192.168.1.20:5000/api',
    );
    config.dispose();
  });

  test('rejects an invalid URL and keeps the current value', () async {
    final config = ServerConfig(initialBaseUrl: 'http://10.0.2.2:5000/api');

    expect(await config.setApiBaseUrl('ftp://bad'), isFalse);
    expect(config.apiBaseUrl, 'http://10.0.2.2:5000/api');
    config.dispose();
  });

  test('ignores the legacy auto-written URL key on startup', () async {
    SharedPreferences.setMockInitialValues({
      apiBaseUrlPrefsKey: 'http://127.0.0.1:9999/api',
    });

    expect(
      await ServerConfig.loadSavedBaseUrl(),
      normalizeApiBaseUrl(AppConfig.apiBaseUrl),
    );
  });

  test('updates the effective key used by notification actions', () async {
    final config = ServerConfig(initialBaseUrl: 'http://10.0.2.2:5000/api');
    await config.setApiBaseUrl('http://192.168.1.20:5000/api');

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(apiBaseUrlPrefsKey),
      'http://192.168.1.20:5000/api',
    );
    config.dispose();
  });
}
