import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/services/plan_time_zone.dart';
import 'package:cidpbuddy/core/services/scheduler_service.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

/// The machine running the tests stands for the destination: Dart cannot
/// change its own zone. The plan was made somewhere else.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AppDatabase db;
  final now = DateTime.now();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    tz.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'pendingNotificationRequests' => <Object?>[],
        'canScheduleExactNotifications' => true,
        _ => null,
      },
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    // Not in the time zone database, so the offset of this machine is used.
    PlanTimeZone.platformZone = () async => 'Test/Here';
  });

  tearDown(() async {
    PlanTimeZone.resetPlatformZone();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    await AppDatabase.resetForTesting();
  });

  /// Midnight or a time of day in [zone], [days] from today.
  DateTime at(String zone, int days, [int hour = 0]) => tz.TZDateTime(
    tz.getLocation(zone),
    now.year,
    now.month,
    now.day + days,
    hour,
  );

  /// A weekly schedule planned in [zone]: the dose of today is taken.
  Future<void> planIn(String zone) async {
    final medication = await db
        .into(db.medications)
        .insert(MedicationsCompanion.insert(name: 'Hizentra', unit: 'g'));
    final schedule = await db
        .into(db.infusionSchedules)
        .insert(
          InfusionSchedulesCompanion.insert(
            medicationId: medication,
            dosage: 4,
            frequencyType: 'weekly',
            startDate: at(zone, -14),
            intakeTimes: const Value('08:00'),
          ),
        );
    for (var week = 0; week < 12; week++) {
      await db.insertPlannedInfusion(
        PlannedInfusionsCompanion.insert(
          date: at(zone, week * 7, 8),
          medicationId: medication,
          dosage: 4,
          scheduleId: Value(schedule),
          isCompleted: Value(week == 0),
        ),
      );
    }
    await db.insertPlannedInfusion(
      PlannedInfusionsCompanion.insert(
        date: at(zone, 5, 15),
        medicationId: medication,
        dosage: 1,
      ),
    );
    await db
        .into(db.planningZones)
        .insert(PlanningZonesCompanion.insert(id: const Value(1), name: zone));
  }

  Future<List<PlannedInfusion>> scheduled() async =>
      (await db.select(db.plannedInfusions).get())
          .where((p) => p.scheduleId != null)
          .toList()
        ..sort((a, b) => a.date.compareTo(b.date));

  // One far east and one far west of wherever this runs.
  for (final zone in ['Pacific/Kiritimati', 'Pacific/Honolulu']) {
    test('a plan made in $zone keeps its time of day, once', () async {
      await planIn(zone);
      await SchedulerService(db).syncPlannedInfusions();
      await SchedulerService(db).syncPlannedInfusions();

      final slots = await scheduled();
      expect(slots.map((s) => s.date), [
        for (var week = 0; week < slots.length; week++)
          DateTime(now.year, now.month, now.day + week * 7, 8),
      ]);
      expect(slots.length, greaterThanOrEqualTo(12));
      expect(slots.first.isCompleted, isTrue);
      expect(slots.skip(1).any((s) => s.isCompleted), isFalse);
      expect(
        (await db.getAllActiveSchedules()).single.startDate,
        DateTime(now.year, now.month, now.day - 14),
      );
      // An appointment made by hand is a fixed point in time.
      final byHand = (await db.select(db.plannedInfusions).get()).singleWhere(
        (p) => p.scheduleId == null,
      );
      expect(byHand.date.isAtSameMomentAs(at(zone, 5, 15)), isTrue);
      expect(await PlanTimeZone(db).hasChanged(), isFalse);
    });
  }

  test('without a known zone, nothing is planned twice', () async {
    await planIn('Pacific/Kiritimati');
    final before = await scheduled();
    PlanTimeZone.platformZone = () async => throw MissingPluginException();
    // Kiritimati is UTC+14: no test machine runs there.
    await SchedulerService(db).syncPlannedInfusions();
    expect(await scheduled(), before);
    expect(await db.getPlanningZone(), 'Pacific/Kiritimati');
  });

  test('the first sync only records the zone', () async {
    expect(await PlanTimeZone(db).hasChanged(), isFalse);
    expect(await PlanTimeZone(db).follow(), isTrue);
    expect(
      await db.getPlanningZone(),
      'offset:${now.timeZoneOffset.inMinutes}',
    );
  });

  test('a zone Dart does not follow yet is not used', () async {
    PlanTimeZone.platformZone = () async => 'Pacific/Kiritimati';
    await PlanTimeZone(db).follow();
    expect(await db.getPlanningZone(), isNull);
  });
}
