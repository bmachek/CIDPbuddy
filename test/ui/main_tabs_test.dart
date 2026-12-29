import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/theme/theme_provider.dart';
import 'package:cidpbuddy/features/inventory/pages/medication_details_page.dart';
import 'package:cidpbuddy/main_screen.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_harness.dart';

void main() {
  final app = AppHarness();
  setUpAll(app.setUpAll);
  setUp(app.setUp);
  tearDown(app.tearDown);

  // Without and with a gesture bar at the bottom of the screen.
  for (final inset in [0.0, 34.0]) {
    for (final (tab, buttons) in [(0, 1), (1, 2), (2, 1)]) {
      testWidgets('tab $tab: buttons sit above the bar, inset $inset', (
        tester,
      ) async {
        tester.view.padding = FakeViewPadding(bottom: inset);
        tester.view.viewPadding = FakeViewPadding(bottom: inset);
        await app.pumpPage(tester, MainScreen(initialIndex: tab));
        final bar = tester.getRect(find.byType(NavigationBar));
        final found = find.byType(FloatingActionButton);
        expect(found, findsNWidgets(buttons));
        for (var i = 0; i < buttons; i++) {
          final gap = bar.top - tester.getRect(found.at(i)).bottom;
          expect(gap, greaterThanOrEqualTo(8));
          expect(gap, lessThan(100));
        }
        await app.unmount(tester);
      });
    }
  }

  testWidgets('the theme can be picked and is remembered', (tester) async {
    await app.pumpPage(tester, const MainScreen(initialIndex: 3));
    expect(find.text('Light'), findsOneWidget);
    await tester.tap(find.text('Light'));
    await AppHarness.settle(tester);
    await tester.tap(find.text('Dark'));
    await AppHarness.settle(tester);
    expect(find.text('Dark'), findsOneWidget);

    final restarted = ThemeProvider();
    await restarted.load();
    expect(restarted.themeMode, ThemeMode.dark);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(ThemeProvider.prefsKey, 'unknown');
    await restarted.load();
    expect(restarted.themeMode, ThemeMode.system);
    await app.unmount(tester);
  });

  testWidgets('low stock stays visible while ordered, missed is not "next"', (
    tester,
  ) async {
    final db = app.db;
    final now = DateTime.now();
    final id = await db
        .into(db.medications)
        .insert(
          MedicationsCompanion.insert(
            name: 'Testmed',
            unit: 'x',
            stock: const Value(2),
            minStock: const Value(14),
          ),
        );
    await db
        .into(db.infusionSchedules)
        .insert(
          InfusionSchedulesCompanion.insert(
            medicationId: id,
            dosage: 1,
            frequencyType: 'daily',
            startDate: DateTime(now.year, now.month, now.day - 30),
          ),
        );
    for (final days in [-20, -2, 2]) {
      await db.insertPlannedInfusion(
        PlannedInfusionsCompanion.insert(
          date: now.add(Duration(days: days)),
          medicationId: id,
          dosage: 1,
        ),
      );
    }
    await db
        .into(db.pendingOrders)
        .insert(
          PendingOrdersCompanion.insert(medicationId: id, medicationQty: 10),
        );
    await app.pumpPage(
      tester,
      const MainScreen(initialIndex: 2),
      size: const Size(390, 2400),
    );
    String day(int days) {
      final date = now.add(Duration(days: days));
      return '${date.month}/${date.day}';
    }

    final text = find
        .byWidgetPredicate(
          (w) =>
              w is RichText &&
              w.text.toPlainText().contains('Overdue since ${day(-2)}') &&
              w.text.toPlainText().contains('Order on the way'),
        )
        .evaluate()
        .map((e) => (e.widget as RichText).text.toPlainText());
    expect(text, hasLength(1));
    expect(text.single, contains('Next: ${day(2)}'));
    await app.unmount(tester);
  });

  testWidgets('discontinuing and deleting are named in a menu', (tester) async {
    await app.pumpPage(
      tester,
      MedicationDetailsPage(medicationId: app.seeded.infusionMedicationId),
    );
    await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
    await AppHarness.settle(tester);
    expect(find.byType(PopupMenuItem<VoidCallback>), findsNWidgets(2));
    await tester.tap(find.text('Discontinue medication'));
    await AppHarness.settle(tester);
    // Still asks first.
    expect(find.text('Discontinue medication?'), findsOneWidget);
    await app.unmount(tester);
  });
}
