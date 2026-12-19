import 'package:shared_preferences/shared_preferences.dart';

/// Persists user preferences and throttling metadata for in-app updates.
class UpdatePreferences {
  static const String _autoCheckKey = 'updater_auto_check_enabled';
  static const String _lastCheckedKey = 'updater_last_checked_ms';
  static const String _skippedVersionKey = 'updater_skipped_version';

  static const Duration autoCheckInterval = Duration(hours: 24);

  Future<bool> isAutoCheckEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_autoCheckKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_autoCheckKey, enabled);
    } catch (_) {}
  }

  Future<DateTime?> getLastCheckedAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(_lastCheckedKey);
      if (ms == null) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      return null;
    }
  }

  Future<void> setLastCheckedAt(DateTime timestamp) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_lastCheckedKey, timestamp.millisecondsSinceEpoch);
    } catch (_) {}
  }

  Future<String?> getSkippedVersion() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_skippedVersionKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setSkippedVersion(String? versionTag) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (versionTag == null || versionTag.isEmpty) {
        await prefs.remove(_skippedVersionKey);
      } else {
        await prefs.setString(_skippedVersionKey, versionTag);
      }
    } catch (_) {}
  }

  Future<bool> shouldRunAutoCheck({DateTime? now}) async {
    final enabled = await isAutoCheckEnabled();
    if (!enabled) return false;
    final lastChecked = await getLastCheckedAt();
    if (lastChecked == null) return true;
    final currentTime = now ?? DateTime.now();
    return currentTime.difference(lastChecked) >= autoCheckInterval;
  }
}
