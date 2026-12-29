import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/services/medication_service.dart';
import 'package:cidpbuddy/features/diary/pages/nerd_stats_page.dart';
import 'package:cidpbuddy/features/diary/services/nerd_stats.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_harness.dart';

void main() {
  final app = AppHarness();
  setUpAll(app.setUpAll);
  setUp(app.setUp);
  tearDown(app.tearDown);

  Future<void> clear() async {
    await app.db.delete(app.db.infusionLog).go();
    await app.db.delete(app.db.diaryEntries).go();
  }

  Future<void> log(DateTime date, int medication, {String? batch}) =>
      app.db.insertInfusionLog(
        InfusionLogCompanion.insert(
          date: date,
          medicationId: medication,
          dosage: 2.5,
          batchNumber: Value(batch),
        ),
      );

  Future<void> entry(DateTime date, {int? strength}) => app.db.insertDiaryEntry(
    DiaryEntriesCompanion.insert(date: date, strengthScore: Value(strength)),
  );

  Future<LifetimeStats> lifetime() async => LifetimeStats.of(
    logs: await app.db.select(app.db.infusionLog).get(),
    entries: await app.db.select(app.db.diaryEntries).get(),
    medications: await app.db.getAllMedications(),
  );

  Future<YearCalendar> calendar(DateTime now, {int firstWeekday = 1}) async =>
      YearCalendar.of(
        logs: await app.db.select(app.db.infusionLog).get(),
        entries: await app.db.select(app.db.diaryEntries).get(),
        medications: await app.db.getAllMedications(),
        symptom: Symptom.strength,
        firstWeekday: firstWeekday,
        now: now,
      );

  test('lifetime totals', () async {
    await clear();
    final infusion = app.seeded.infusionMedicationId;
    // Three Mondays, one of them with two infusions, and a Tuesday.
    await log(DateTime(2026, 3, 2, 8), infusion, batch: 'P1');
    await log(DateTime(2026, 3, 2, 20), infusion, batch: ' p1 ');
    await log(DateTime(2026, 3, 9, 8), infusion, batch: 'P2');
    await log(DateTime(2026, 3, 16, 8), infusion, batch: '');
    await log(DateTime(2026, 3, 24, 8), infusion);
    await log(DateTime(2026, 3, 3), app.seeded.pillMedicationId, batch: 'X');
    // Four days in a row across the start of daylight saving, then a gap.
    for (final day in [27, 28, 29, 30]) {
      await entry(DateTime(2026, 3, day, 23, 30));
    }
    await entry(DateTime(2026, 3, 30, 8));
    await entry(DateTime(2026, 4, 2));

    final stats = await lifetime();
    expect(stats.since, DateTime(2026, 3, 2, 8));
    expect(stats.infusions, 5);
    expect(stats.batches, 2);
    expect(stats.entries, 6);
    expect(stats.longestStreak, 4);
    expect(stats.usualInterval, 7);
    expect(stats.commonWeekday, DateTime.monday);
    expect(stats.totals.map((t) => (t.count, t.dose)), [(5, 12.5), (1, 2.5)]);
  });

  test('nothing recorded', () async {
    await clear();
    final stats = await lifetime();
    expect(
      (stats.since, stats.longestStreak, stats.usualInterval),
      (null, 0, null),
    );
    expect(stats.commonWeekday, isNull);
    expect(stats.totals, isEmpty);
  });

  test('two weekdays on a par: none is the most common', () async {
    await clear();
    await log(DateTime(2026, 3, 2), app.seeded.infusionMedicationId);
    await log(DateTime(2026, 3, 5), app.seeded.infusionMedicationId);
    expect((await lifetime()).commonWeekday, isNull);
  });

  test('the calendar covers a year in whole weeks', () async {
    await clear();
    for (final (first, now) in [
      (1, DateTime(2026, 6, 30, 23)),
      (7, DateTime(2026, 6, 30)),
      (6, DateTime(2024, 2, 29)),
      (1, DateTime(2026, 6, 29)),
    ]) {
      final result = await calendar(now, firstWeekday: first);
      expect(result.start.weekday, first);
      expect(result.dayCount, inInclusiveRange(365, 371));
      expect(result.dayAt(result.dayCount - 1), calendarDay(now));
      expect(result.indexOf(result.today), result.dayCount - 1);
    }
  });

  test(
    'a day shows the average score and whether there was an infusion',
    () async {
      await clear();
      await entry(DateTime(2026, 6, 1, 8), strength: 4);
      await entry(DateTime(2026, 6, 1, 20), strength: 7);
      await entry(DateTime(2026, 6, 2));
      await entry(DateTime(2020, 6, 1), strength: 1);
      await log(DateTime(2026, 6, 3), app.seeded.infusionMedicationId);
      await log(DateTime(2026, 6, 4), app.seeded.pillMedicationId);

      final result = await calendar(DateTime(2026, 6, 30));
      expect(result.scores, {DateTime.utc(2026, 6, 1): 5.5});
      expect(result.infusionDays, {DateTime.utc(2026, 6, 3)});
    },
  );

  test('the forecast agrees with the inventory', () async {
    final forecasts = StockForecast.of(
      medications: await app.db.getAllMedications(),
      schedules: await app.db.watchSchedules().first,
      openOrderItems: await app.db.watchAllPendingOrderItems().first,
    );
    expect(forecasts, isNotEmpty);
    final service = MedicationService(app.db);
    for (final forecast in forecasts) {
      final days = await service.calculateDaysRemaining(forecast.medication);
      expect(forecast.days, days!.floor());
      expect(forecast.daysWithOrders, greaterThanOrEqualTo(forecast.days));
      expect(forecast.medication.discontinuedAt, isNull);
    }
    final days = forecasts.map((f) => f.days).toList();
    expect(days, [...days]..sort());
  });

  test('open orders extend the forecast, low stock is flagged', () async {
    // Seeded: 2 bottles, 4 per week, warning below 4 days.
    final infusion = (await app.db.getAllMedications()).firstWhere(
      (m) => m.id == app.seeded.infusionMedicationId,
    );
    final forecast = StockForecast.of(
      medications: [infusion],
      schedules: await app.db.watchSchedules().first,
      openOrderItems: [
        PendingOrderItem(
          id: 1,
          orderId: 1,
          medicationId: infusion.id,
          quantity: 8,
        ),
        PendingOrderItem(id: 2, orderId: 1, accessoryId: 1, quantity: 50),
      ],
    ).single;
    expect((forecast.days, forecast.daysWithOrders), (3, 17));
    expect(forecast.isLow, isTrue);
  });

  testWidgets('steps from day to day through the year', (tester) async {
    await clear();
    final now = DateTime.now();
    await entry(DateTime(now.year, now.month, now.day, 0, 1), strength: 8);
    await app.pumpPage(
      tester,
      const NerdStatsPage(),
      size: const Size(390, 2400),
    );
    IconButton button(String tooltip) => tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip(tooltip),
        matching: find.byType(IconButton),
      ),
    );

    expect(find.text('Strength: 8 of 10'), findsOneWidget);
    expect(button('Next day').onPressed, isNull);
    await tester.tap(find.byTooltip('Previous day'));
    await tester.pump();
    expect(find.text('Strength: 8 of 10'), findsNothing);
    expect(find.textContaining('No rating'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Next day'));
    await tester.pump();
    expect(find.text('Strength: 8 of 10'), findsOneWidget);
    await app.unmount(tester);
  });
}
