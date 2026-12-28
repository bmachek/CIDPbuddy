import 'package:shared_preferences/shared_preferences.dart';

/// The premedication timer's stored settings, shared by the settings page and
/// the timer itself.
///
/// The timer counts millilitres at one per minute and signals before each
/// further one, so [volumeMl] ml take one minute less than their number.
abstract final class PremedTimerSettings {
  static const String _volumeKey = 'hyqvia_timer_ml';
  static const String _suggestedKey = 'hyqvia_timer_enabled';

  /// Written by the settings page of earlier builds, but never read by the
  /// timer. Honoured as long as no volume has been picked in the timer.
  static const String _legacyMinutesKey = 'hyqvia_timer_duration';

  static const int _defaultVolumeMl = 15;
  static const int defaultMinutes = _defaultVolumeMl - 1;

  static int volumeMl(SharedPreferences prefs) {
    final stored = prefs.getInt(_volumeKey);
    if (stored != null) return stored;
    final legacyMinutes = prefs.getInt(_legacyMinutesKey);
    return legacyMinutes == null ? _defaultVolumeMl : legacyMinutes + 1;
  }

  static Future<void> setVolumeMl(SharedPreferences prefs, int ml) =>
      prefs.setInt(_volumeKey, ml);

  static int minutes(SharedPreferences prefs) => volumeMl(prefs) - 1;

  static Future<void> setMinutes(SharedPreferences prefs, int minutes) =>
      setVolumeMl(prefs, minutes + 1);

  /// Whether to offer the timer after an infusion that uses it.
  static bool isSuggested(SharedPreferences prefs) =>
      prefs.getBool(_suggestedKey) ?? true;

  static Future<void> setSuggested(SharedPreferences prefs, bool value) =>
      prefs.setBool(_suggestedKey, value);
}
