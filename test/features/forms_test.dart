import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/diary/pages/add_diary_entry_page.dart';
import 'package:cidpbuddy/features/diary/pages/add_infusion_page.dart';
import 'package:cidpbuddy/features/diary/pages/statistics_page.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/features/inventory/pages/shopping_wizard_dialog.dart';
import 'package:cidpbuddy/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_harness.dart';

void main() {
  final app = AppHarness();
  setUpAll(app.setUpAll);
  setUp(app.setUp);
  tearDown(app.tearDown);

  /// Opens [page] on top of a home page, so that it can close itself.
  Future<void> open(WidgetTester tester, Widget page) async {
    await app.pumpPage(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => Scaffold(body: page)),
            ),
            child: const Text('open'),
          ),
        ),
      ),
      size: const Size(600, 3000),
    );
    await tester.tap(find.text('open'));
    await AppHarness.settle(tester);
  }

  group('diary entry', () {
    testWidgets('unrated symptoms stay empty', (tester) async {
      await open(tester, const AddDiaryEntryPage());
      expect(find.text('Not rated'), findsNWidgets(5));

      await tester.tap(find.text('7').first);
      await AppHarness.settle(tester);
      expect(find.text('Not rated'), findsNWidgets(4));
      // Skipping the question about the scale keeps the score.
      await tester.tap(find.text('Skip'));
      await AppHarness.settle(tester);

      await tester.tap(find.byType(ElevatedButton));
      await AppHarness.settle(tester);
      final entry = (await app.db.select(app.db.diaryEntries).get()).last;
      expect(entry.strengthScore, 7);
      expect(entry.sensoryScore, isNull);
      expect(entry.painScore, isNull);
      await app.unmount(tester);
    });

    testWidgets('fatigue and pain explain their scale without asking', (
      tester,
    ) async {
      await open(tester, const AddDiaryEntryPage());
      expect(find.text('1 = hardly any · 10 = very severe'), findsNWidgets(2));
      expect(find.textContaining('10 = '), findsNWidgets(2));

      await tester.tap(find.text('7').at(Symptom.pain.index));
      await AppHarness.settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      await app.unmount(tester);
    });

    for (final (answer, legend, highIsGood) in [
      ('10 = full strength', '1 = very weak · 10 = full strength', true),
      ('10 = very weak', '1 = full strength · 10 = very weak', false),
    ]) {
      testWidgets('asks once what a 10 means: $answer', (tester) async {
        await open(tester, const AddDiaryEntryPage());
        await tester.tap(find.text('7').first);
        await AppHarness.settle(tester);
        await tester.tap(find.text(answer));
        await AppHarness.settle(tester);
        expect(find.text(legend), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(Symptom.strength.highIsGood(prefs), highIsGood);
        expect(Symptom.balance.highIsGood(prefs), isNull);

        await tester.tap(find.text('3').first);
        await AppHarness.settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        await app.unmount(tester);
      });
    }

    testWidgets('the question fits a small phone with large text', (
      tester,
    ) async {
      for (final locale in AppLocalizations.supportedLocales) {
        await app.pumpPage(
          tester,
          const AddDiaryEntryPage(),
          locale: locale,
          size: const Size(320, 568),
          textScale: 1.3,
        );
        final seven = find.text('7').at(Symptom.sensory.index);
        await tester.ensureVisible(seven);
        await AppHarness.settle(tester);
        await tester.tap(seven);
        await AppHarness.settle(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await app.unmount(tester);
      }
    });

    testWidgets('a rating can be removed again', (tester) async {
      final entry = (await app.db.select(app.db.diaryEntries).get()).last;
      await open(tester, AddDiaryEntryPage(initialEntry: entry));
      expect(find.text('Not rated'), findsNothing);
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      await AppHarness.settle(tester);
      await tester.tap(find.byType(ElevatedButton));
      await AppHarness.settle(tester);
      final saved = (await app.db.select(app.db.diaryEntries).get())
          .singleWhere((e) => e.id == entry.id);
      expect(saved.strengthScore, isNull);
      expect(saved.painScore, entry.painScore);
      await app.unmount(tester);
    });
  });

  group('logging an infusion', () {
    Future<PlannedInfusion> planned() => (app.db.select(
      app.db.plannedInfusions,
    )..where((t) => t.id.equals(app.seeded.plannedInfusionId))).getSingle();

    Future<void> pickMedication(WidgetTester tester) async {
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await AppHarness.settle(tester);
      await tester.tap(find.textContaining('Hizentra').last);
      await AppHarness.settle(tester);
    }

    TextField doseField(WidgetTester tester) => tester.widget<TextField>(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Dosage / units',
      ),
    );

    for (final (answer, isDone) in [
      ('Yes, mark as done', true),
      ('No, an extra one', false),
    ]) {
      testWidgets('asks whether it was the planned one: $answer', (
        tester,
      ) async {
        await open(tester, const AddInfusionPage());
        expect(doseField(tester).controller!.text, isEmpty);
        await pickMedication(tester);
        // The dose and the unit of the schedule, not an invented 1.
        expect(doseField(tester).controller!.text, '4');
        expect(doseField(tester).decoration!.suffixText, 'Flasche');

        await tester.tap(find.byType(ElevatedButton));
        await AppHarness.settle(tester);
        expect((await planned()).isCompleted, isFalse);
        await tester.tap(find.text(answer));
        await AppHarness.settle(tester);
        expect((await planned()).isCompleted, isDone);
        expect(await app.db.select(app.db.infusionLog).get(), hasLength(7));
        await app.unmount(tester);
      });
    }
  });

  testWidgets('supplies are counted per infusion, not per bottle', (
    tester,
  ) async {
    final med = (await app.db.getAllMedications()).first;
    await open(tester, ShoppingWizardDialog(initialMedication: med));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, '38');
    await AppHarness.settle(tester);
    // 2 + 38 bottles at 4 each are 10 infusions; 3 sets are there, 7 are
    // missing, and they come in tens.
    expect(tester.widget<TextField>(fields.last).controller!.text, '10');
    await app.unmount(tester);
  });

  group('editing an order', () {
    Future<PendingOrder> order() async =>
        (await app.db.select(app.db.pendingOrders).get()).single;

    Future<int> addUnlinked() async {
      final id = await app.db
          .into(app.db.accessories)
          .insert(AccessoriesCompanion.insert(name: 'Plaster', unit: 'pcs'));
      await app.db.insertPendingOrderItem(
        PendingOrderItemsCompanion.insert(
          orderId: app.seeded.pendingOrderId,
          accessoryId: Value(id),
          quantity: 2.5,
        ),
      );
      return id;
    }

    testWidgets('keeps supplies added by hand', (tester) async {
      final plaster = await addUnlinked();
      await open(tester, ShoppingWizardDialog(orderToEdit: await order()));
      expect(find.text('Plaster'), findsOneWidget);

      await tester.tap(find.byType(ElevatedButton));
      await AppHarness.settle(tester);
      final items = await app.db.getPendingOrderItems(
        app.seeded.pendingOrderId,
      );
      expect(
        {for (final i in items) i.accessoryId: i.quantity},
        {null: 4.0, app.seeded.accessoryId: 10.0, plaster: 2.5},
      );
      await app.unmount(tester);
    });

    testWidgets('keeps a corrected amount when the quantity changes', (
      tester,
    ) async {
      final med = (await app.db.getAllMedications()).first;
      await open(tester, ShoppingWizardDialog(initialMedication: med));
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.last, '3');
      await AppHarness.settle(tester);
      await tester.enterText(fields.first, '40');
      await AppHarness.settle(tester);
      expect(tester.widget<TextField>(fields.last).controller!.text, '3');
      await app.unmount(tester);
    });
  });

  testWidgets('statistics do not mix medications', (tester) async {
    for (var day = 0; day < 20; day++) {
      await app.db.insertInfusionLog(
        InfusionLogCompanion.insert(
          date: DateTime.now().subtract(Duration(days: day)),
          medicationId: app.seeded.pillMedicationId,
          dosage: 1,
        ),
      );
    }
    await app.pumpPage(
      tester,
      const StatisticsPage(),
      size: const Size(600, 2000),
    );
    // Six infusions of 4 bottles, although tablets are logged more recently.
    expect(find.text('Total infusions'), findsOneWidget);
    expect(find.text('6'), findsOneWidget);
    expect(find.text('24.0 Flasche'), findsOneWidget);

    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await AppHarness.settle(tester);
    await tester.tap(find.textContaining('Paracetamol').last);
    await AppHarness.settle(tester);
    expect(find.text('Total intakes'), findsOneWidget);
    expect(find.text('20.0 Stk'), findsOneWidget);
    await app.unmount(tester);
  });
}
