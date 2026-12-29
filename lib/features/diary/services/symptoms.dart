import 'package:shared_preferences/shared_preferences.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/l10n/generated/app_localizations.dart';

/// The five symptoms a diary entry rates from 1 to 10.
enum Symptom {
  strength,
  sensory,
  fatigue,
  pain,
  balance;

  int? scoreOf(DiaryEntry entry) => switch (this) {
    strength => entry.strengthScore,
    sensory => entry.sensoryScore,
    fatigue => entry.fatigueScore,
    pain => entry.painScore,
    balance => entry.balanceScore,
  };

  String label(AppLocalizations l10n) => switch (this) {
    strength => l10n.symptomStrength,
    sensory => l10n.symptomSensory,
    fatigue => l10n.symptomFatigue,
    pain => l10n.symptomPain,
    balance => l10n.symptomBalance,
  };

  /// "Pain: 9" can only mean a lot of pain. "Strength: 9" is a strong day to
  /// one patient and a severe weakness to another, and the diary never said
  /// which. Reading it the wrong way round would turn every conclusion into
  /// its opposite, so for these symptoms the patient has to say.
  bool get isAmbiguous => switch (this) {
    strength || sensory || balance => true,
    fatigue || pain => false,
  };

  String get _directionKey => 'symptom_high_is_good_$name';

  /// Whether a high score is a good one; null while the patient has not said.
  bool? highIsGood(SharedPreferences prefs) =>
      isAmbiguous ? prefs.getBool(_directionKey) : false;

  /// How bad [score] is from 1 to 10, whichever way round the scale is used.
  static int severity(int score, {required bool highIsGood}) =>
      highIsGood ? 11 - score : score;

  Future<void> setHighIsGood(SharedPreferences prefs, bool value) =>
      prefs.setBool(_directionKey, value);
}
