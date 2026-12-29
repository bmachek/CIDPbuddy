import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/diary/pages/statistics_page.dart';
import 'package:cidpbuddy/features/diary/pages/wearing_off_page.dart';
import 'package:cidpbuddy/features/diary/services/wearing_off.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/app_harness.dart';

void main() {
  DateTime day(int n, [int hour = 9]) => DateTime(2026, 3, 1 + n, hour);

  /// Weekly infusions, rated on the evening of each of [scores]' days.
  WearingOffAnalysis weekly(
    List<Map<int, int>> scores, {
    bool? highIsGood = false,
  }) => WearingOffAnalysis.analyze(
    infusions: [for (var c = 0; c <= scores.length; c++) day(c * 7)],
    ratings: [
      for (final (c, cycle) in scores.indexed)
        for (final MapEntry(:key, :value) in cycle.entries)
          (date: day(c * 7 + key, 19), score: value),
    ],
    highIsGood: highIsGood,
    now: day(scores.length * 7 + 2),
  );

  group('analysis', () {
    test('finds a symptom that gets worse before the next infusion', () {
      final result = weekly([
        for (var c = 0; c < 4; c++) {1: 3, 3: 3, 5: 5, 6: 6},
      ]);
      expect(result.verdict, WearingOffVerdict.wearingOff);
      expect(result.cycleLength, 7);
      expect((result.worseCycles, result.comparedCycles), (4, 4));
      expect(result.averageChange, 2.5);
      expect(result.onsetDay, 5);
      expect(result.today, 2);
    });

    test('the direction of the scale decides', () {
      final scores = [
        for (var c = 0; c < 4; c++) {1: 8, 6: 4},
      ];
      expect(
        weekly(scores, highIsGood: true).verdict,
        WearingOffVerdict.wearingOff,
      );
      expect(weekly(scores).verdict, WearingOffVerdict.noPattern);
      expect(
        weekly(scores, highIsGood: null).verdict,
        WearingOffVerdict.directionUnknown,
      );
    });

    test('a slow change over months is not wearing off', () {
      final result = weekly([
        for (var c = 0; c < 8; c++) {1: 2 + c, 6: 2 + c},
      ]);
      expect(result.verdict, WearingOffVerdict.noPattern);
      expect(result.averageChange, 0);
    });

    test('one bad cycle is no pattern', () {
      final result = weekly([
        {1: 2, 6: 10},
        {1: 3, 6: 3},
        {1: 3, 6: 3},
      ]);
      expect(result.averageChange, greaterThan(1));
      expect(result.verdict, WearingOffVerdict.noPattern);
    });

    test('needs three cycles with early and late ratings', () {
      final result = weekly([
        {1: 2, 6: 9},
        {1: 2, 6: 9},
        {1: 2},
        {6: 9},
      ]);
      expect(result.verdict, WearingOffVerdict.notEnoughData);
      expect(result.comparedCycles, 2);
    });

    test('a rating before the infusion belongs to the old cycle', () {
      final result = WearingOffAnalysis.analyze(
        infusions: [day(0, 12), day(7, 12)],
        ratings: [
          (date: day(7, 8), score: 8),
          (date: day(7, 20), score: 2),
          (date: day(-1), score: 5),
        ],
        highIsGood: false,
        now: day(8),
      );
      expect(result.points, [
        (cycle: 0, day: 7, score: 8),
        (cycle: 1, day: 0, score: 2),
      ]);
    });

    test('infusions on consecutive days are one course', () {
      final result = WearingOffAnalysis.analyze(
        infusions: [
          for (var c = 0; c < 3; c++)
            for (var d = 0; d < 5; d++) day(c * 28 + d),
        ],
        ratings: [
          (date: day(2, 19), score: 5), // during the course
          (date: day(4, 19), score: 4),
          (date: day(25, 19), score: 6),
        ],
        highIsGood: false,
        now: day(62),
      );
      expect(result.cycleLength, 24);
      expect(result.points.map((p) => p.day), [0, 21]);
    });

    test('a long pause does not count', () {
      final result = WearingOffAnalysis.analyze(
        infusions: [for (var c = 0; c < 4; c++) day(c * 7)],
        ratings: [(date: day(100), score: 9)],
        highIsGood: false,
        now: day(100),
      );
      expect(result.points, isEmpty);
      expect(result.today, isNull);
    });

    test('copes with no data and with infusions every other day', () {
      WearingOffAnalysis run(List<DateTime> infusions) =>
          WearingOffAnalysis.analyze(
            infusions: infusions,
            ratings: [(date: day(3), score: 4)],
            highIsGood: false,
            now: day(20),
          );
      expect(run([]).verdict, WearingOffVerdict.notEnoughData);
      expect(run([day(0)]).verdict, WearingOffVerdict.notEnoughData);
      expect(
        run([for (var i = 0; i < 9; i++) day(i * 2)]).verdict,
        WearingOffVerdict.cycleTooShort,
      );
    });
  });

  group('page', () {
    final app = AppHarness();
    setUpAll(app.setUpAll);
    setUp(app.setUp);
    tearDown(app.tearDown);

    testWidgets('asks for the direction before it concludes', (tester) async {
      await app.db.delete(app.db.diaryEntries).go();
      final now = DateTime.now();
      // The seed has weekly infusions at 9:00, 7 to 42 days ago.
      for (var week = 1; week <= 6; week++) {
        for (final (d, score) in [(1, 8), (6, 4)]) {
          await app.db.insertDiaryEntry(
            DiaryEntriesCompanion.insert(
              date: DateTime(now.year, now.month, now.day - 7 * week + d, 19),
              strengthScore: Value(score),
              painScore: Value(score),
            ),
          );
        }
      }
      await app.pumpPage(
        tester,
        const StatisticsPage(),
        size: const Size(600, 2400),
      );
      await tester.tap(find.text('Wearing-off radar'));
      await AppHarness.settle(tester);
      expect(find.byType(WearingOffPage), findsOneWidget);
      expect(find.text('One question first'), findsOneWidget);

      await tester.tap(find.text('Very good'));
      await AppHarness.settle(tester);
      expect(find.text('Worse towards the end of the cycle'), findsOneWidget);
      expect(find.textContaining('6 of 6 cycles'), findsOneWidget);

      await tester.tap(find.text('Very bad'));
      await AppHarness.settle(tester);
      expect(find.text('No clear pattern'), findsOneWidget);

      await tester.tap(find.text('Pain'));
      await AppHarness.settle(tester);
      expect(find.text('Very good'), findsNothing);
      expect(find.text('No clear pattern'), findsOneWidget);
      await app.unmount(tester);
    });
  });
}
