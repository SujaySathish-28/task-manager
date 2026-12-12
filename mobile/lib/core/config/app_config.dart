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

  /// Base URL of the Python voice gateway (no `/voice` suffix).
  ///
  ///   flutter run --dart-define=VOICE_API_URL=http://10.0.2.2:8000
  static const String voiceApiUrl = String.fromEnvironment(
    'VOICE_API_URL',
    defaultValue: 'http://10.0.2.2:8000',
  );

  /// Picovoice access key used by the on-device wake-word engine.
  ///
  /// Supplied at build time and never logged. Restrict the key to this
  /// Android package in the Picovoice Console.
  static const String porcupineAccessKey = String.fromEnvironment(
    'PORCUPINE_ACCESS_KEY',
    defaultValue: '',
  );

  static const Duration requestTimeout = Duration(seconds: 20);
  static const Duration voiceChatTimeout = Duration(seconds: 45);
  static const Duration voiceSpeechTimeout = Duration(seconds: 20);
  static const Duration wakeWordCaptureTimeout = Duration(seconds: 20);
  static const double wakeWordSensitivity = 0.5;
  static const String appVersion = '1.0.0';
}
