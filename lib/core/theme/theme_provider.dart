import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Holds the choice between the light, the dark and the device's colour
/// scheme and persists it across launches.
class ThemeProvider extends ChangeNotifier {
  static const String prefsKey = 'app_theme';

  ThemeMode _themeMode = ThemeMode.system;

  ThemeMode get themeMode => _themeMode;

  /// Reads the stored choice. Called before `runApp`, so that the first frame
  /// does not flash in the wrong colours.
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _themeMode =
          ThemeMode.values.asNameMap()[prefs.getString(prefsKey)] ??
          ThemeMode.system;
    } catch (e) {
      debugPrint('ThemeProvider.load failed: $e');
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, mode.name);
    } catch (e) {
      debugPrint('ThemeProvider.setThemeMode failed: $e');
    }
  }
}
