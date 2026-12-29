import 'package:intl/intl.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/l10n/generated/app_localizations.dart';

/// "Daily", "Every 2 weeks", … for a treatment schedule.
String scheduleFrequencyLabel(
  AppLocalizations l10n,
  InfusionSchedule schedule,
) => switch (schedule.frequencyType) {
  'daily' => l10n.frequencyDaily,
  'weekly' when schedule.intervalValue == 2 => l10n.frequencyBiweekly,
  'weekly' => l10n.frequencyWeekly,
  'interval' => l10n.frequencyEveryNDays(schedule.intervalValue ?? 0),
  'weekdays' => l10n.frequencyWeekdaysShort,
  _ => '',
};

/// The weekdays of a schedule ("Mon, Thu"), empty if it has none.
String scheduleWeekdays(String localeTag, InfusionSchedule schedule) {
  if (schedule.frequencyType != 'weekdays') return '';
  // intl starts the week on Sunday, the database stores Monday as 1.
  final names = DateFormat.E(localeTag).dateSymbols.STANDALONESHORTWEEKDAYS;
  final days =
      (schedule.selectedWeekdays ?? '')
          .split(',')
          .map((d) => int.tryParse(d.trim()))
          .nonNulls
          .where((d) => d >= 1 && d <= 7)
          .toList()
        ..sort();
  return days.map((d) => names[d % 7]).join(', ');
}
