import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/inventory/pages/travel_page.dart';
import 'package:cidpbuddy/features/inventory/services/travel_plan.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_harness.dart';

void main() {
  // A Thursday.
  final now = DateTime(2026, 1, 1, 12);

  Medication medication(int id, {double stock = 0, DateTime? discontinued}) =>
      Medication(
        id: id,
        name: 'M$id',
        dosage: '',
        stock: stock,
        minStock: 0,
        unit: 'x',
        type: MedicationType.infusion,
        packageSize: 1,
        trackBatchNumber: true,
        trackWeight: true,
        useTimer: false,
        createdAt: now,
        discontinuedAt: discontinued,
      );

  InfusionSchedule schedule(
    int medication,
    String type,
    double dosage, {
    String times = '08:00',
    bool isActive = true,
  }) => InfusionSchedule(
    id: medication,
    medicationId: medication,
    dosage: dosage,
    frequencyType: type,
    intervalValue: 1,
    startDate: DateTime(2025, 12, 4),
    isActive: isActive,
    intakeTimes: times,
  );

  TravelPlan plan(
    Trip trip, {
    required List<Medication> medications,
    List<InfusionSchedule> schedules = const [],
    List<PlannedInfusion> planned = const [],
    List<Accessory> accessories = const [],
    List<MedicationAccessory> links = const [],
  }) => TravelPlan.of(
    trip: trip,
    medications: medications,
    schedules: schedules,
    planned: planned,
    accessories: accessories,
    links: links,
    now: now,
  );

  final trip = Trip(
    from: DateTime(2026, 1, 8),
    to: DateTime(2026, 1, 15),
    reserveDays: 0,
  );

  test('counts departure, return and reserve days', () {
    TravelItem daily(Trip trip) => plan(
      trip,
      medications: [medication(1, stock: 100)],
      schedules: [schedule(1, 'daily', 0.5, times: '08:00,20:00')],
    ).medications.single;

    expect((daily(trip).doses, daily(trip).needed), (16, 8));
    final withReserve = daily(trip.copyWith(reserveDays: 3));
    expect((withReserve.doses, withReserve.needed), (22, 11));
    expect(withReserve.isShort, isFalse);
    // Used before: tonight, then six full days.
    expect(withReserve.leftAtDeparture, 100 - 6.5);
  });

  test('says what is missing by the day of departure', () {
    // Thursdays: today's is over, the 8th and 15th are on the trip.
    final result = plan(
      trip,
      medications: [medication(1, stock: 5)],
      schedules: [schedule(1, 'weekly', 4)],
      accessories: [
        Accessory(
          id: 7,
          name: 'Set',
          stock: 1,
          minStock: 0,
          unit: 'x',
          packageSize: 1,
        ),
      ],
      links: [
        MedicationAccessory(
          id: 1,
          medicationId: 1,
          accessoryId: 7,
          defaultQuantity: 2,
          isMandatory: true,
        ),
      ],
    );
    final infusion = result.medications.single;
    expect((infusion.doses, infusion.needed, infusion.missing), (2, 8, 3));
    final set = result.supplies.single;
    expect((set.needed, set.missing), (4, 3));
  });

  test('stopped medication, missing schedules and manual appointments', () {
    final result = plan(
      trip,
      medications: [
        medication(1, discontinued: now),
        medication(2),
        medication(3),
        medication(4),
      ],
      schedules: [
        schedule(1, 'daily', 1),
        schedule(3, 'daily', 1, isActive: false),
      ],
      planned: [
        PlannedInfusion(
          id: 1,
          date: DateTime(2026, 1, 10, 9),
          medicationId: 4,
          dosage: 30,
          isCompleted: false,
        ),
      ],
    );
    expect(result.asNeeded.map((m) => m.id), [2, 3]);
    expect(result.medications.single.needed, 30);
  });

  test('a trip survives saving, in calendar days', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(Trip.load(prefs), isNull);
    await trip.copyWith(packed: {'report'}, reserveDays: 5).save(prefs);
    final loaded = Trip.load(prefs)!;
    expect((loaded.from, loaded.to), (trip.from, trip.to));
    expect((loaded.reserveDays, loaded.packed.single), (5, 'report'));
    await prefs.setString('travel_trip', '{broken');
    expect(Trip.load(prefs), isNull);
  });

  group('page', () {
    final app = AppHarness();
    setUpAll(app.setUpAll);
    setUp(app.setUp);
    tearDown(app.tearDown);

    testWidgets('ticks are kept, and dropped when more is needed', (
      tester,
    ) async {
      final today = DateTime.now();
      final prefs = await SharedPreferences.getInstance();
      await Trip(
        from: DateTime(today.year, today.month, today.day + 1),
        to: DateTime(today.year, today.month, today.day + 7),
      ).save(prefs);
      await app.pumpPage(
        tester,
        const TravelPage(),
        size: const Size(390, 2400),
      );
      expect(find.textContaining('0 of '), findsOneWidget);
      await tester.tap(find.text('Sharps container'));
      await tester.tap(find.text('Paracetamol 500 mg Filmtabletten'));
      await tester.pump();
      expect(find.textContaining('2 of '), findsOneWidget);
      expect(Trip.load(prefs)!.packed, hasLength(2));

      await tester.tap(find.byTooltip('One reserve day more'));
      await tester.pump();
      expect(find.text('Reserve: 4 days'), findsOneWidget);
      expect(find.textContaining('1 of '), findsOneWidget);

      await tester.tap(find.text('Delete trip'));
      await AppHarness.settle(tester);
      await tester.tap(find.text('Delete'));
      await AppHarness.settle(tester);
      expect(find.text('Choose travel dates'), findsOneWidget);
      expect(Trip.load(prefs), isNull);
      await app.unmount(tester);
    });

    testWidgets('the date picker opens for a trip under way', (tester) async {
      final today = DateTime.now();
      await app.pumpPage(
        tester,
        TravelPage(
          initialTrip: Trip(
            from: DateTime(today.year, today.month, today.day - 3),
            to: DateTime(today.year, today.month, today.day + 4),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.edit_rounded));
      await AppHarness.settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(DateRangePickerDialog), findsOneWidget);
      await app.unmount(tester);
    });
  });
}
