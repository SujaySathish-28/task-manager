import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_config.dart';

/// SharedPreferences key used by background notification handlers so reminder
/// actions call the same API host the app is currently using.
const String apiBaseUrlPrefsKey = 'taskflow_api_base_url';

/// Stores only an explicit user override. Older builds auto-wrote
/// [apiBaseUrlPrefsKey] with the emulator default, so reading that key on
/// startup would override a newer APK's build-time default.
const String _apiBaseUrlOverrideKey = 'taskflow_api_base_url_override';

String normalizeApiBaseUrl(String value) {
  var normalized = value.trim();
  if (normalized.isEmpty) return normalized;
  if (!normalized.contains('://')) normalized = 'http://$normalized';
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

bool isValidApiBaseUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Runtime server address. The build-time [AppConfig.apiBaseUrl] is the
/// default, but users can change it on the sign-in screen so a physical phone
/// can point at a LAN/deployed backend instead of the emulator-only default.
class ServerConfig extends ChangeNotifier {
  ServerConfig({String? initialBaseUrl})
    : _apiBaseUrl = normalizeApiBaseUrl(
        initialBaseUrl ?? AppConfig.apiBaseUrl,
      );

  static Future<String> loadSavedBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_apiBaseUrlOverrideKey);
    if (saved != null) {
      final normalized = normalizeApiBaseUrl(saved);
      if (isValidApiBaseUrl(normalized)) return normalized;
    }
    return normalizeApiBaseUrl(AppConfig.apiBaseUrl);
  }

  String _apiBaseUrl;

  String get apiBaseUrl => _apiBaseUrl;

  Future<bool> setApiBaseUrl(String value) async {
    final normalized = normalizeApiBaseUrl(value);
    if (!isValidApiBaseUrl(normalized)) return false;
    if (normalized == _apiBaseUrl) return true;
    _apiBaseUrl = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_apiBaseUrlOverrideKey, normalized);
    await prefs.setString(apiBaseUrlPrefsKey, normalized);
    notifyListeners();
    return true;
  }
}
