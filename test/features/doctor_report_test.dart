import 'dart:convert';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/diary/pages/doctor_report_page.dart';
import 'package:cidpbuddy/features/diary/services/doctor_report.dart';
import 'package:cidpbuddy/features/diary/services/doctor_report_pdf.dart';
import 'package:cidpbuddy/features/diary/services/schedule_label.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/l10n/generated/app_localizations.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../support/app_harness.dart';

void main() {
  final app = AppHarness();
  setUpAll(() async {
    await app.setUpAll();
    await initializeDateFormatting();
  });
  setUp(app.setUp);
  tearDown(app.tearDown);

  final now = DateTime(2026, 6, 30, 12);

  Future<DoctorReport> report({int months = 3}) async => DoctorReport.build(
    logs: await app.db.select(app.db.infusionLog).get(),
    entries: await app.db.select(app.db.diaryEntries).get(),
    medications: await app.db.getAllMedications(),
    schedules: await app.db.getAllActiveSchedules(),
    highIsGood: (s) => s == Symptom.strength ? true : null,
    months: months,
    now: now,
  );

  Future<void> clear() async {
    await app.db.delete(app.db.infusionLog).go();
    await app.db.delete(app.db.diaryEntries).go();
  }

  Future<void> log(
    DateTime date,
    int medication,
    double dose, {
    String? note,
  }) => app.db.insertInfusionLog(
    InfusionLogCompanion.insert(
      date: date,
      medicationId: medication,
      dosage: dose,
      notes: Value(note),
    ),
  );

  test('sums up only the period', () async {
    await clear();
    final infusion = app.seeded.infusionMedicationId;
    await log(DateTime(2026, 3, 29), infusion, 100);
    await log(DateTime(2026, 5, 2), infusion, 4, note: ' ');
    await log(DateTime(2026, 6, 2), infusion, 4.5, note: 'Headache');
    await log(DateTime(2026, 6, 3), app.seeded.pillMedicationId, 1);
    for (final (day, strength) in [(1, 4), (2, 7), (3, null)]) {
      await app.db.insertDiaryEntry(
        DiaryEntriesCompanion.insert(
          date: DateTime(2026, 6, day),
          strengthScore: Value(strength),
          systolicBP: Value(120.0 + day),
        ),
      );
    }

    final result = await report();
    expect(result.from, DateTime(2026, 3, 30));
    expect(result.infusions, hasLength(2));
    expect(result.doseCount, 3);
    expect(result.entryCount, 3);
    final hizentra = result.medications.first;
    expect((hizentra.count, hizentra.totalDose), (2, 8.5));
    expect(result.months.map((m) => m.month), [3, 4, 5, 6]);
    expect(result.symptoms, {
      Symptom.strength: [null, null, null, 5.5],
    });
    expect(result.scales, {Symptom.strength: true});
    final systolic = result.vitals[Vital.systolic]!;
    expect(
      (systolic.count, systolic.average, systolic.lowest, systolic.latest),
      (3, 122, 121, 123),
    );
    expect(result.vitals.keys, [Vital.systolic]);
    expect(result.notes.map((n) => n.text), ['Headache']);
    expect(result.cycleMedication?.id, infusion);
  });

  test('a medication stopped long ago is left out', () async {
    await clear();
    Future<bool> listed() async => (await report()).medications.any(
      (m) => m.medication.id == app.seeded.discontinuedMedicationId,
    );
    Future<void> stoppedOn(DateTime date) =>
        (app.db.update(app.db.medications)
              ..where((m) => m.id.equals(app.seeded.discontinuedMedicationId)))
            .write(MedicationsCompanion(discontinuedAt: Value(date)));

    await stoppedOn(DateTime(2025));
    expect(await listed(), isFalse);
    await stoppedOn(DateTime(2026, 5));
    expect(await listed(), isTrue);
    expect((await report()).isEmpty, isTrue);
  });

  test('weekdays start on Monday', () {
    final schedule = InfusionSchedule(
      id: 1,
      medicationId: 1,
      dosage: 1,
      frequencyType: 'weekdays',
      selectedWeekdays: '7,1,4',
      startDate: now,
      isActive: true,
    );
    expect(scheduleWeekdays('en', schedule), 'Mon, Thu, Sun');
  });

  test('a PDF is made in every language, whatever the notes contain', () async {
    await clear();
    for (var day = 0; day < 365; day += 3) {
      await log(
        now.subtract(Duration(days: day)),
        app.seeded.infusionMedicationId,
        4,
        note: day == 0
            ? '💉 Привет ${'A very long note without an end. ' * 400}'
            : null,
      );
      await app.db.insertDiaryEntry(
        DiaryEntriesCompanion.insert(
          date: now.subtract(Duration(days: day, hours: 5)),
          strengthScore: Value(1 + day % 10),
          painScore: Value(1 + day % 7),
        ),
      );
    }
    final data = await report(months: 12);
    for (final locale in AppHarness.locales) {
      final bytes = await DoctorReportPdf(
        data,
        l10n: lookupAppLocalizations(locale),
        localeTag: locale.toLanguageTag(),
        patient: 'Erika Mustermann, 1.1.1970',
        includeNotes: true,
      ).build();
      expect(latin1.decode(bytes.sublist(0, 5)), '%PDF-');
    }
  });

  testWidgets('nothing recorded, nothing to share', (tester) async {
    await clear();
    await app.pumpPage(tester, const DoctorReportPage());
    expect(find.text('Nothing was recorded in this period.'), findsOneWidget);
    for (final label in ['Share PDF', 'Save PDF']) {
      final button = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text(label),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(button.onPressed, isNull);
    }
    await app.unmount(tester);
  });
}
