import 'package:shared_preferences/shared_preferences.dart';

/// Persists user preferences across app sessions.
class SettingsService {
  static const _keyLastIp = 'last_ip';
  static const _keyNoiseThreshold = 'noise_threshold';
  static const _keyCryThreshold = 'cry_threshold';
  static const _keyNightMode = 'night_mode';

  static final SettingsService instance = SettingsService._();
  SettingsService._();

  SharedPreferences? _prefs;

  Future<void> init() async {
    _prefs ??= await SharedPreferences.getInstance();
  }

  /// Last-used monitor IP address (viewer side).
  String? get lastIp => _prefs?.getString(_keyLastIp);
  set lastIp(String? v) {
    if (v != null && v.isNotEmpty) {
      _prefs?.setString(_keyLastIp, v);
    } else {
      _prefs?.remove(_keyLastIp);
    }
  }

  /// Any-noise trigger level: 0.0â€“1.0 (default 0.15).
  double get noiseThreshold => _prefs?.getDouble(_keyNoiseThreshold) ?? 0.15;
  set noiseThreshold(double v) => _prefs?.setDouble(_keyNoiseThreshold, v);

  /// Cry-level trigger threshold: 0.0â€“1.0 (default 0.50).
  double get cryThreshold => _prefs?.getDouble(_keyCryThreshold) ?? 0.50;
  set cryThreshold(double v) => _prefs?.setDouble(_keyCryThreshold, v);

  /// Whether night mode (max brightness) is enabled on monitor.
  bool get nightMode => _prefs?.getBool(_keyNightMode) ?? false;
  set nightMode(bool v) => _prefs?.setBool(_keyNightMode, v);
}
