import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/services/scheduler_service.dart';
import 'package:cidpbuddy/features/reminders/services/notification_service.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AppDatabase db;
  late List<MethodCall> calls;

  List<int> idsOf(String method) => [
    for (final call in calls.where((c) => c.method == method))
      (call.arguments as Map)['id'] as int,
  ];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    tz.initializeTimeZones();
    tz.setLocalLocation(tz.UTC);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'pendingNotificationRequests' => <Object?>[],
        'canScheduleExactNotifications' => true,
        _ => null,
      };
    });
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    await AppDatabase.resetForTesting();
  });

  Future<int> addSchedule({String times = '08:00'}) async {
    final med = await db
        .into(db.medications)
        .insert(MedicationsCompanion.insert(name: 'Hizentra', unit: 'g'));
    return db
        .into(db.infusionSchedules)
        .insert(
          InfusionSchedulesCompanion.insert(
            medicationId: med,
            dosage: 4,
            frequencyType: 'daily',
            startDate: DateTime.now(),
            intakeTimes: Value(times),
          ),
        );
  }

  test('overlapping syncs plan every intake once', () async {
    await addSchedule();
    await Future.wait([
      for (var i = 0; i < 4; i++) SchedulerService(db).syncPlannedInfusions(),
    ]);

    final planned = await db.select(db.plannedInfusions).get();
    expect(planned, isNotEmpty);
    expect(planned.map((p) => p.date).toSet(), hasLength(planned.length));
  });

  test('a sync requested during another one sees the new schedule', () async {
    await addSchedule();
    final first = SchedulerService(db).syncPlannedInfusions();
    final second = await addSchedule(times: '20:00');
    await SchedulerService(db).syncPlannedInfusions();
    await first;

    final planned = await db.select(db.plannedInfusions).get();
    expect(planned.where((p) => p.scheduleId == second), isNotEmpty);
  });

  test('the same slot cannot be inserted twice', () async {
    final schedule = await addSchedule();
    for (var i = 0; i < 2; i++) {
      await db.insertPlannedSlotIfMissing(
        scheduleId: schedule,
        date: DateTime(2030, 1, 1, 8),
        medicationId: 1,
        dosage: 4,
      );
    }
    final row = await db.select(db.plannedInfusions).getSingle();
    expect(row.date, DateTime(2030, 1, 1, 8));
    expect(row.scheduleId, schedule);
    expect(row.isCompleted, isFalse);
  });

  test('duplicates of earlier builds go, the confirmed intake stays', () async {
    final schedule = await addSchedule();
    Future<int> plan({required bool done, int? scheduleId}) => db
        .into(db.plannedInfusions)
        .insert(
          PlannedInfusionsCompanion.insert(
            date: DateTime(2030, 1, 1, 8),
            medicationId: 1,
            dosage: 4,
            scheduleId: Value(scheduleId),
            isCompleted: Value(done),
          ),
        );
    final open = await plan(done: false, scheduleId: schedule);
    final confirmed = await plan(done: true, scheduleId: schedule);
    // Added by hand: no schedule, so never a duplicate.
    final manual = [await plan(done: false), await plan(done: false)];

    expect(await db.dedupePlannedSlots(), [open]);
    final left = await db.select(db.plannedInfusions).get();
    expect(left.map((p) => p.id), [confirmed, ...manual]);
  });

  test('the premedication timer leaves treatment reminders alone', () async {
    await NotificationService().cancelPremedicationTimer();
    expect(idsOf('cancel'), unorderedEquals([9998, 9999]));
  });

  group('quiet hours', () {
    Future<List<int>> remindersFor(DateTime date) async {
      await NotificationService().scheduleTreatmentReminders(
        PlannedInfusion(
          id: 7,
          date: date,
          medicationId: 1,
          dosage: 1,
          isCompleted: false,
        ),
      );
      return idsOf('zonedSchedule');
    }

    test('the first reminder comes at the chosen time', () async {
      expect(await remindersFor(DateTime(2100, 1, 1, 22)), [700]);
    });

    test('an intake without a time does not ring at midnight', () async {
      expect(await remindersFor(DateTime(2100)), isEmpty);
    });

    test('during the day all reminders are registered', () async {
      expect(await remindersFor(DateTime(2100, 1, 1, 10)), hasLength(7));
    });
  });
}
