/// Central application configuration.
///
/// The API base URL is supplied at build time so no environment file or secret
/// ever ships inside the app bundle:
///
///   flutter run --dart-define=API_BASE_URL=http://10.0.2.2:5000/api
///
/// `10.0.2.2` is the host loopback address as seen from the Android emulator.
/// A physical device must use the development machine's LAN address, and
/// production builds must use an HTTPS endpoint.
class AppConfig {
  const AppConfig._();

  static const String appName = 'Taskflow';
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:5000/api',
  );
  static const Duration requestTimeout = Duration(seconds: 20);
  static const String appVersion = '1.0.0';
}
