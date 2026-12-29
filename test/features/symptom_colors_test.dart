import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/core/theme/app_theme.dart';
import 'package:cidpbuddy/features/diary/pages/diary_page.dart';
import 'package:cidpbuddy/features/diary/providers/diary_provider.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_harness.dart';

void main() {
  final app = AppHarness();
  setUpAll(app.setUpAll);
  setUp(app.setUp);
  tearDown(app.tearDown);

  testWidgets('symptom colours follow what a 10 means to the patient', (
    tester,
  ) async {
    await app.db.delete(app.db.diaryEntries).go();
    await app.db.insertDiaryEntry(
      DiaryEntriesCompanion.insert(
        date: DateTime.now(),
        strengthScore: const Value(9),
        painScore: const Value(9),
        balanceScore: const Value(2),
      ),
    );
    await app.pumpPage(tester, const DiaryPage(), size: const Size(600, 3000));

    Color? colorOf(IconData icon) =>
        tester.widget<Icon>(find.byIcon(icon)).color;
    final red = AppTheme.lightTheme.colorScheme.error;
    const status = AppStatusColors.light;

    // Not answered yet: no judgement. Pain can only mean one thing.
    expect(colorOf(Icons.fitness_center_rounded), status.inactive);
    expect(colorOf(Icons.balance_rounded), status.inactive);
    expect(colorOf(Icons.bolt_rounded), red);

    final diary = Provider.of<DiaryProvider>(
      tester.element(find.byType(DiaryPage)),
      listen: false,
    );
    await diary.setHighIsGood(Symptom.strength, true);
    await diary.setHighIsGood(Symptom.balance, true);
    await AppHarness.settle(tester);
    expect(colorOf(Icons.fitness_center_rounded), status.success);
    expect(colorOf(Icons.balance_rounded), red);

    await diary.setHighIsGood(Symptom.strength, false);
    await AppHarness.settle(tester);
    expect(colorOf(Icons.fitness_center_rounded), red);
    await app.unmount(tester);
  });

  test('the answer survives a restart of the app', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await DiaryProvider(app.db).setHighIsGood(Symptom.sensory, true);
    final restarted = DiaryProvider(app.db);
    expect(restarted.highIsGood(Symptom.sensory), isNull);
    await pumpEventQueue();
    expect(restarted.highIsGood(Symptom.sensory), isTrue);
    expect(restarted.highIsGood(Symptom.strength), isNull);
    expect(restarted.highIsGood(Symptom.pain), isFalse);
  });
}
