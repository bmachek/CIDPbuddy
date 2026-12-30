import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/diary/pages/dashboard_page.dart';
import 'package:cidpbuddy/features/diary/pages/diary_page.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import '../support/app_harness.dart';

void main() {
  final app = AppHarness();
  setUpAll(app.setUpAll);
  setUp(app.setUp);
  tearDown(app.tearDown);

  Future<void> pump(WidgetTester tester, Widget page) =>
      app.pumpPage(tester, page, size: const Size(600, 3000));

  Future<PlannedInfusion?> intake(int id) => (app.db.select(
    app.db.plannedInfusions,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  testWidgets('an intake can be skipped, and that can be undone', (
    tester,
  ) async {
    final id = app.seeded.plannedInfusionId;
    await pump(tester, const DashboardPage());
    await tester.tap(
      find.byTooltip(RegExp('More actions for Immunglobulin')).first,
    );
    await AppHarness.settle(tester);
    expect(find.text('Move'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
    await tester.tap(find.text('Skip'));
    await AppHarness.settle(tester);
    expect((await intake(id))!.isCompleted, isTrue);
    expect(await app.db.select(app.db.infusionLog).get(), hasLength(6));

    await tester.tap(find.text('Undo'));
    await AppHarness.settle(tester);
    expect((await intake(id))!.isCompleted, isFalse);
    await app.unmount(tester);
  });

  testWidgets('an appointment added by hand can be deleted', (tester) async {
    final all = await app.db.select(app.db.plannedInfusions).get();
    final manual = all.singleWhere((p) => p.scheduleId == null).id;
    await pump(tester, const DashboardPage());
    await tester.tap(find.byTooltip(RegExp('More actions for Paracetamol')));
    await AppHarness.settle(tester);
    await tester.tap(find.text('Delete'));
    await AppHarness.settle(tester);
    expect(await intake(manual), isNotNull);
    await tester.tap(find.text('Delete').last);
    await AppHarness.settle(tester);
    expect(await intake(manual), isNull);
    await app.unmount(tester);
  });

  testWidgets('deliveries stay visible when nothing is planned', (
    tester,
  ) async {
    await app.db.delete(app.db.plannedInfusions).go();
    await pump(tester, const DashboardPage());
    expect(find.text('All done!'), findsOneWidget);
    expect(find.byTooltip('Edit order'), findsOneWidget);
    await app.unmount(tester);
  });

  testWidgets('an unreadable plan is not "All done!"', (tester) async {
    await app.db.customStatement('DROP TABLE planned_infusions');
    await pump(tester, const DashboardPage());
    expect(find.text('All done!'), findsNothing);
    expect(find.text('The data could not be loaded.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    await app.unmount(tester);
  });

  testWidgets('diary cards name medication, dose and unit', (tester) async {
    await app.db.insertInfusionLog(
      InfusionLogCompanion.insert(
        date: DateTime.now(),
        medicationId: app.seeded.pillMedicationId,
        dosage: 2.25,
        notes: const Value('x'),
      ),
    );
    await pump(tester, const DiaryPage());
    expect(find.text('Paracetamol 500 mg Filmtabletten'), findsWidgets);
    expect(find.text('2.25 Stk'), findsOneWidget);
    await app.unmount(tester);
  });

  testWidgets('a missed intake says from which day it is', (tester) async {
    await pump(tester, const DashboardPage());
    final day = DateTime.now().subtract(const Duration(days: 2));
    final date = DateFormat.Md('en').format(day);
    expect(
      find.textContaining(RegExp('^Missed: .*$date.* 1 Stk')),
      findsOneWidget,
    );
    await app.unmount(tester);
  });
}
