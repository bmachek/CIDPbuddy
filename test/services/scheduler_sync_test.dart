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

  group('planning around now', () {
    final now = DateTime.now();
    DateTime at(int hour, int minute, {int day = 0}) =>
        DateTime(now.year, now.month, now.day + day, hour, minute);

    Future<InfusionSchedule> schedule(int id) => (db.select(
      db.infusionSchedules,
    )..where((t) => t.id.equals(id))).getSingle();

    Future<int> plan(int scheduleId, DateTime date, {bool done = false}) => db
        .into(db.plannedInfusions)
        .insert(
          PlannedInfusionsCompanion.insert(
            date: date,
            medicationId: 1,
            dosage: 4,
            scheduleId: Value(scheduleId),
            isCompleted: Value(done),
          ),
        );

    /// The open intakes up to the end of today.
    Future<List<DateTime>> open() async => [
      for (final p in await db.select(db.plannedInfusions).get())
        if (!p.isCompleted && p.date.isBefore(at(0, 0, day: 1))) p.date,
    ]..sort();

    Future<void> edit(int id, String times) async {
      final edited = (await schedule(id)).copyWith(intakeTimes: Value(times));
      await SchedulerService(db).updateSchedule(edited);
      await SchedulerService(db).syncPlannedInfusions();
    }

    test('a new schedule starts with the next intake', () async {
      await addSchedule(times: '00:01,23:59');
      await SchedulerService(db).syncPlannedInfusions();
      expect(await open(), [at(23, 59)]);
    });

    test('a confirmed dose is not asked for again at the new time', () async {
      final id = await addSchedule(times: '00:01');
      await plan(id, at(0, 1), done: true);
      await edit(id, '23:59');
      expect(await open(), isEmpty);
      // Tomorrow it is due at the new time.
      final dates = (await db.select(db.plannedInfusions).get()).map(
        (p) => p.date,
      );
      expect(dates, contains(at(23, 59, day: 1)));
      expect(dates, isNot(contains(at(0, 1, day: 1))));
    });

    test('with two doses a day the other one stays due', () async {
      final id = await addSchedule(times: '00:01,23:59');
      await plan(id, at(0, 1), done: true);
      await plan(id, at(23, 59));
      await edit(id, '00:02,23:58');
      expect(await open(), [at(23, 58)]);
    });

    test('missed intakes survive an edit', () async {
      final id = await addSchedule(times: '00:01');
      await plan(id, at(8, 0, day: -2));
      await plan(id, at(0, 1));
      await edit(id, '00:02');
      expect(await open(), [at(8, 0, day: -2), at(0, 2)]);
    });

    test('a skipped or moved intake is not planned again', () async {
      await addSchedule(times: '23:59');
      final service = SchedulerService(db);
      await service.syncPlannedInfusions();
      Future<PlannedInfusion> on(DateTime date) => (db.select(
        db.plannedInfusions,
      )..where((t) => t.date.equals(date))).getSingle();

      await service.moveTreatment(
        await on(at(23, 59, day: 1)),
        at(12, 0, day: 2),
        'moved',
      );
      final skipped = await on(at(23, 59));
      await service.skipTreatment(skipped, 'skipped');
      await service.syncPlannedInfusions();
      expect(await open(), isEmpty);
      expect((await on(at(23, 59, day: 1))).isCompleted, isTrue);
      final moved = await on(at(12, 0, day: 2));
      expect(moved.isCompleted, isFalse);
      expect(moved.scheduleId, isNull);

      await service.restoreTreatment(skipped);
      expect(await open(), [at(23, 59)]);
    });
  });

  group('tapping a reminder', () {
    Future<int> planned() async {
      final schedule = await addSchedule();
      return db
          .into(db.plannedInfusions)
          .insert(
            PlannedInfusionsCompanion.insert(
              date: DateTime.now().subtract(const Duration(hours: 1)),
              medicationId: 1,
              dosage: 4,
              scheduleId: Value(schedule),
            ),
          );
    }

    Future<void> tap(String action, int id) async {
      notificationTapBackground(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: action,
          payload: '$id',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    Future<PlannedInfusion> intake(int id) => (db.select(
      db.plannedInfusions,
    )..where((t) => t.id.equals(id))).getSingle();

    test('done logs the intake and cancels the follow-ups', () async {
      final id = await planned();
      await tap('complete_infusion', id);
      expect((await intake(id)).isCompleted, isTrue);
      expect(await db.select(db.infusionLog).get(), hasLength(1));
      expect(idsOf('cancel'), contains(id * 100 + 1));
    });

    test('a failure is shown and the follow-ups stay', () async {
      final id = await planned();
      await db.customStatement('DROP TABLE infusion_log');
      await tap('complete_infusion', id);
      expect((await intake(id)).isCompleted, isFalse);
      expect(idsOf('cancel'), isEmpty);
      expect(idsOf('show'), [id * 100]);
    });

    test('skip leaves an intake alone that is already done', () async {
      final id = await planned();
      await db.completePlannedInfusion(id);
      await tap('skip_infusion', id);
      expect((await intake(id)).notes, isNull);
    });
  });

  test('reminders name the medication and the dose', () async {
    await addSchedule();
    final med = (await db.getAllMedications()).single;
    await NotificationService().scheduleTreatmentReminders(
      PlannedInfusion(
        id: 7,
        date: DateTime(2100, 1, 1, 10),
        medicationId: med.id,
        dosage: 2.5,
        isCompleted: false,
      ),
      medication: med,
    );
    final bodies = [
      for (final call in calls.where((c) => c.method == 'zonedSchedule'))
        (call.arguments as Map)['body'] as String,
    ];
    expect(bodies, hasLength(7));
    expect(bodies, everyElement(contains('Hizentra (2.5 g)')));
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
