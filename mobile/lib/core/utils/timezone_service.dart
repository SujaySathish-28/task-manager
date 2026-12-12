import 'package:flutter_timezone/flutter_timezone.dart';

/// Provides the device's IANA timezone so the existing Express dashboard can
/// compute local-day boundaries correctly. Falls back to UTC when the platform
/// cannot report a zone.
abstract interface class TimezoneService {
  Future<String> current();
}

class DeviceTimezoneService implements TimezoneService {
  String? _cached;

  @override
  Future<String> current() async {
    if (_cached != null) return _cached!;
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      _cached = info.identifier;
      return _cached!;
    } catch (_) {
      _cached = 'UTC';
      return _cached!;
    }
  }
}
