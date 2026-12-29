import 'dart:math';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/services/medication_service.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';

/// A calendar day in UTC, so that day arithmetic survives daylight saving.
DateTime calendarDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);

typedef MedicationTotal = ({Medication medication, int count, double dose});

/// Totals over everything that was ever recorded.
///
/// Only what the app really knows: needles, pump hours or grams of
/// immunoglobulin are not recorded and would have to be made up.
class LifetimeStats {
  const LifetimeStats._({
    required this.since,
    required this.infusions,
    required this.batches,
    required this.entries,
    required this.longestStreak,
    required this.usualInterval,
    required this.commonWeekday,
    required this.totals,
  });

  factory LifetimeStats.of({
    required List<InfusionLogData> logs,
    required List<DiaryEntry> entries,
    required List<Medication> medications,
  }) {
    final byId = {for (final m in medications) m.id: m};
    final infusions = [
      for (final log in logs)
        if (byId[log.medicationId]?.type == MedicationType.infusion) log,
    ];
    final infusionDays = _days(infusions.map((l) => l.date));
    final gaps = [
      for (var i = 1; i < infusionDays.length; i++)
        infusionDays[i].difference(infusionDays[i - 1]).inDays,
    ]..sort();
    final dates = [...logs.map((l) => l.date), ...entries.map((e) => e.date)];

    return LifetimeStats._(
      since: dates.isEmpty
          ? null
          : dates.reduce((a, b) => a.isBefore(b) ? a : b),
      infusions: infusions.length,
      batches: {
        for (final log in infusions)
          if (log.batchNumber?.trim() case final batch? when batch.isNotEmpty)
            batch.toUpperCase(),
      }.length,
      entries: entries.length,
      longestStreak: _longestStreak(_days(entries.map((e) => e.date))),
      usualInterval: gaps.isEmpty ? null : gaps[gaps.length ~/ 2],
      commonWeekday: _commonWeekday(infusionDays),
      totals: [
        for (final medication in medications)
          if (logs.where((l) => l.medicationId == medication.id).toList()
              case final own when own.isNotEmpty)
            (
              medication: medication,
              count: own.length,
              dose: own.fold(0, (sum, log) => sum + log.dosage),
            ),
      ]..sort((a, b) => b.count.compareTo(a.count)),
    );
  }

  /// First record of any kind; null when there is none.
  final DateTime? since;
  final int infusions;
  final int batches;
  final int entries;

  /// Most consecutive days with a diary entry.
  final int longestStreak;

  /// Median number of days between infusion days.
  final int? usualInterval;

  /// 1 = Monday; null without infusions or while two weekdays are tied.
  final int? commonWeekday;

  /// Per medication, because their units differ. Most frequent first.
  final List<MedicationTotal> totals;

  /// Distinct calendar days, oldest first.
  static List<DateTime> _days(Iterable<DateTime> dates) =>
      dates.map(calendarDay).toSet().toList()..sort();

  static int _longestStreak(List<DateTime> days) {
    var longest = 0;
    var current = 0;
    for (var i = 0; i < days.length; i++) {
      final follows = i > 0 && days[i].difference(days[i - 1]).inDays == 1;
      current = follows ? current + 1 : 1;
      longest = max(longest, current);
    }
    return longest;
  }

  static int? _commonWeekday(List<DateTime> days) {
    if (days.isEmpty) return null;
    final counts = <int, int>{};
    for (final day in days) {
      counts.update(day.weekday, (n) => n + 1, ifAbsent: () => 1);
    }
    final most = counts.values.reduce(max);
    final winners = counts.keys.where((day) => counts[day] == most);
    return winners.length == 1 ? winners.single : null;
  }
}

/// The past year as whole weeks, for a calendar heatmap.
class YearCalendar {
  YearCalendar._(this.start, this.today, this.scores, this.infusionDays);

  /// [firstWeekday] is 1 for Monday to 7 for Sunday.
  factory YearCalendar.of({
    required List<InfusionLogData> logs,
    required List<DiaryEntry> entries,
    required List<Medication> medications,
    required Symptom symptom,
    required int firstWeekday,
    required DateTime now,
  }) {
    final today = calendarDay(now);
    final yearAgo = DateTime.utc(today.year, today.month, today.day - 364);
    final start = yearAgo.subtract(
      Duration(days: (yearAgo.weekday - firstWeekday) % 7),
    );
    bool shown(DateTime day) => !day.isBefore(start) && !day.isAfter(today);

    final scores = <DateTime, List<int>>{};
    for (final entry in entries) {
      final day = calendarDay(entry.date);
      if (symptom.scoreOf(entry) case final score? when shown(day)) {
        (scores[day] ??= []).add(score);
      }
    }
    final infusionIds = {
      for (final m in medications)
        if (m.type == MedicationType.infusion) m.id,
    };
    return YearCalendar._(
      start,
      today,
      scores.map(
        (day, all) => MapEntry(day, all.reduce((a, b) => a + b) / all.length),
      ),
      {
        for (final log in logs)
          if (infusionIds.contains(log.medicationId) &&
              shown(calendarDay(log.date)))
            calendarDay(log.date),
      },
    );
  }

  /// First day of the first week.
  final DateTime start;
  final DateTime today;

  /// Average score per rated day.
  final Map<DateTime, double> scores;
  final Set<DateTime> infusionDays;

  int get dayCount => today.difference(start).inDays + 1;
  int get weekCount => (dayCount / 7).ceil();
  DateTime dayAt(int index) => start.add(Duration(days: index));
  int indexOf(DateTime day) => day.difference(start).inDays;
}

/// How long the stock of one medication lasts.
class StockForecast {
  const StockForecast._(this.medication, this.days, this.daysWithOrders);

  final Medication medication;
  final int days;

  /// Including open orders; equals [days] when there are none.
  final int daysWithOrders;

  /// The patient's own warning threshold, as in the inventory.
  bool get isLow => medication.minStock > 0 && days <= medication.minStock;

  /// Medications in use that have a schedule, the scarcest first. Uses the
  /// same average consumption as the inventory, so both show the same date.
  static List<StockForecast> of({
    required List<Medication> medications,
    required List<InfusionSchedule> schedules,
    required List<PendingOrderItem> openOrderItems,
  }) {
    final result = <StockForecast>[];
    for (final medication in medications) {
      if (medication.discontinuedAt != null) continue;
      final perDay = MedicationService.dailyRequirement(
        schedules.where((s) => s.medicationId == medication.id && s.isActive),
      );
      if (perDay <= 0) continue;
      final ordered = openOrderItems
          .where((i) => i.medicationId == medication.id)
          .fold(0.0, (sum, item) => sum + item.quantity);
      final stock = max(0.0, medication.stock);
      result.add(
        StockForecast._(
          medication,
          (stock / perDay).floor(),
          ((stock + ordered) / perDay).floor(),
        ),
      );
    }
    return result..sort((a, b) => a.days.compareTo(b.days));
  }
}
