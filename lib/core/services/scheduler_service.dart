import 'dart:io';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import '../database/database.dart';
import '../../features/reminders/services/notification_service.dart';
import '../l10n/l10n_ext.dart';
import '../l10n/locale_provider.dart';
import '../../l10n/generated/app_localizations.dart';
import 'plan_time_zone.dart';

class SchedulerService {
  final AppDatabase db;

  SchedulerService(this.db);

  /// The sync that is running and the one waiting for it. Static because the
  /// pages and the app start each create their own [SchedulerService].
  static Future<void>? _running;
  static Future<void>? _queued;

  /// Synchronizes planned infusions from active schedules.
  ///
  /// Runs never overlap within an isolate: a call made while a sync is running
  /// waits for it and then syncs again, because it may have been triggered by
  /// a change the running one no longer sees. Further calls share that queued
  /// run. (Across isolates, [AppDatabase.insertPlannedSlotIfMissing] is what
  /// keeps slots unique.)
  Future<void> syncPlannedInfusions() {
    final queued = _queued;
    if (queued != null) return queued;
    final running = _running;
    if (running == null) return _startSync();

    final next = running.then((_) {}, onError: (_) {}).then((_) {
      _queued = null;
      return _startSync();
    });
    _queued = next;
    return next;
  }

  Future<void> _startSync() {
    late final Future<void> run;
    run = _syncPlannedInfusions().whenComplete(() {
      if (identical(_running, run)) _running = null;
    });
    _running = run;
    return run;
  }

  /// Generates missing entries for the next 90 days.
  /// Notifications are scheduled only for the next 7 days to avoid Android's
  /// alarm limits, and further capped on iOS to stay under its pending-request ceiling.
  Future<void> _syncPlannedInfusions() async {
    // Every isolate caches the preferences. The background service lives for
    // days, so without this it would re-schedule reminders with the quiet
    // hours and intervals from when it was started.
    await (await SharedPreferences.getInstance()).reload();

    // Before anything compares dates: after a flight the stored ones still
    // stand for the time of day at home.
    final canPlan = await PlanTimeZone(db).follow();

    // Self-heal: drop exact-duplicate active schedules from the old double-tap
    // bug and cancel their now-removed reminders. Without this, every duplicate
    // keeps generating its own valid planned infusions and alarms, so a single
    // medication can fire dozens of reminders at the same time.
    final removedReminderIds = [
      ...await db.dedupeActiveSchedules(),
      ...await db.dedupePlannedSlots(),
    ];
    for (final id in removedReminderIds) {
      try {
        await NotificationService().cancelTreatmentReminders(id);
      } catch (e) {
        // Best-effort: a failed cancel must not abort the rest of the sync.
      }
    }

    final activeSchedules = await db.getAllActiveSchedules();
    // Skip schedules whose medication no longer exists (e.g. a restore whose
    // backup referenced an absent medication). Generating for them would
    // recreate orphaned planned infusions on every sync — actionless rows that
    // can neither be confirmed nor permanently removed.
    final medications = {for (final m in await db.getAllMedications()) m.id: m};
    final validSchedules = activeSchedules
        .where((s) => medications.containsKey(s.medicationId))
        .toList();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final lookAhead = today.add(const Duration(days: 90));
    final notificationLookAhead = today.add(const Duration(days: 7));

    // Phase 1: Generate missing entries
    // Bulk fetch existing entries for efficiency
    final existingEntries = await (db.select(
      db.plannedInfusions,
    )..where((t) => t.date.isBetweenValues(today, lookAhead))).get();

    // Create a lookup for efficiency
    final existingSet = existingEntries
        .map((e) => '${e.scheduleId}_${e.date.toIso8601String()}')
        .toSet();

    // With the zone unclear, new slots would come on top of the existing ones
    // instead of matching them. The plan reaches 90 days ahead, so waiting for
    // the next sync costs nothing.
    for (final schedule in canPlan ? validSchedules : <InfusionSchedule>[]) {
      final dates = datesFor(schedule, today, lookAhead);
      for (final date in dates) {
        // A time that has already passed when it is first planned was never
        // announced, so it cannot have been missed: a schedule set up in the
        // afternoon starts with the next intake. Midnight stands for "no
        // time" and means the whole day.
        if (date.isBefore(now) && date != today) continue;
        final key = '${schedule.id}_${date.toIso8601String()}';

        if (!existingSet.contains(key)) {
          // Remember it for this run too, so a repeated intake time cannot
          // insert the same slot twice.
          existingSet.add(key);
          await db.insertPlannedSlotIfMissing(
            scheduleId: schedule.id,
            date: date,
            medicationId: schedule.medicationId,
            dosage: schedule.dosage,
          );
        }
      }
    }

    // Phase 2: Ensure all uncompleted entries within the reminder window have reminders.
    // Snooze/hourly follow-ups extend up to 3h after treatment.date, so a sync that
    // runs shortly after the intake time must still re-schedule those follow-ups —
    // otherwise the user gets no reminder at all once treatment.date has passed.
    final reminderWindowStart = now.subtract(const Duration(hours: 3));

    // Cancel reminders for any treatment that might currently hold pending alarms
    // in our window. Reminders for completed treatments are also cleared.
    final allKnownTreatments = await (db.select(
      db.plannedInfusions,
    )..where((t) => t.date.isBiggerThanValue(reminderWindowStart))).get();
    for (final t in allKnownTreatments) {
      await NotificationService().cancelTreatmentReminders(t.id);
    }

    // Re-schedule for everything still actionable. scheduleTreatmentReminders
    // skips individual slots whose time has already passed. Ordered soonest
    // first so the iOS budget below (if it runs out) drops the furthest-out
    // treatments rather than an arbitrary DB-order subset.
    final upcomingTreatments =
        await (db.select(db.plannedInfusions)
              ..where(
                (t) =>
                    t.date.isBiggerThanValue(reminderWindowStart) &
                    t.date.isSmallerThanValue(notificationLookAhead) &
                    t.isCompleted.equals(false),
              )
              ..orderBy([(t) => OrderingTerm(expression: t.date)]))
            .get();

    // iOS silently drops any local notification scheduled once ~64 requests
    // are pending — with no error, just no alarm. Each treatment can add up
    // to 7 (initial + 3 snooze + 3 hourly), so a handful of multi-dose
    // medications in the 7-day window blow past that easily. Stop scheduling
    // once we'd risk hitting the ceiling instead of losing reminders at
    // random; Android has no such limit so it keeps its previous behavior.
    int? remainingIosBudget;
    if (Platform.isIOS) {
      const iosSafePendingLimit = 60;
      final pendingNow = await NotificationService()
          .getPendingNotificationCount();
      remainingIosBudget = iosSafePendingLimit - pendingNow;
    }

    for (final treatment in upcomingTreatments) {
      if (remainingIosBudget != null) {
        if (remainingIosBudget <= 0) break;
        remainingIosBudget -= 7;
      }
      await NotificationService().scheduleTreatmentReminders(
        treatment,
        medication: medications[treatment.medicationId],
      );
    }

    // Phase 3: Sweep stale OS alarms — see [sweepStaleReminders].
    await sweepStaleReminders();
  }

  /// Cancels every pending treatment reminder that should no longer fire:
  /// orphans whose PlannedInfusion is gone (a discontinued/deleted medication,
  /// or duplicate schedules from the old double-tap bug) and, importantly,
  /// reminders for intakes that are already confirmed or skipped.
  ///
  /// Completed intakes are included because cancellation at confirmation time
  /// is not guaranteed to have happened: on iOS the "Erledigt" action runs in a
  /// headless engine that can fail before it gets to cancel anything, and a
  /// confirmation written by one isolate does not clear alarms another isolate
  /// scheduled. Sweeping against the current DB state makes the follow-ups stop
  /// regardless of which path confirmed the intake.
  Future<void> sweepStaleReminders() async {
    final allPlanned = await db.select(db.plannedInfusions).get();
    final openIds = allPlanned
        .where((e) => !e.isCompleted)
        .map((e) => e.id)
        .toSet();
    await NotificationService().cancelStaleTreatmentReminders(openIds);
  }

  /// Saves an edited schedule and re-plans its open intakes.
  ///
  /// Doses of today that are already confirmed keep counting: they move to the
  /// new times in order, so that shifting the time never asks for a second
  /// dose on the same day. Intakes missed on earlier days stay open.
  Future<void> updateSchedule(InfusionSchedule schedule) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final removed = await db.transaction(() async {
      await db.updateSchedule(schedule);
      final slots =
          await (db.select(db.plannedInfusions)
                ..where(
                  (t) =>
                      t.scheduleId.equals(schedule.id) &
                      t.date.isBiggerOrEqualValue(today),
                )
                ..orderBy([(t) => OrderingTerm(expression: t.date)]))
              .get();
      final open = slots.where((s) => !s.isCompleted).toList();
      await (db.delete(
        db.plannedInfusions,
      )..where((t) => t.id.isIn([for (final s in open) s.id]))).go();

      final times = datesFor(schedule, today, tomorrow).toSet().toList()
        ..sort();
      final done = slots
          .where(
            (s) =>
                s.isCompleted &&
                s.date.isBefore(tomorrow) &&
                s.medicationId == schedule.medicationId,
          )
          .toList();
      final openTimes = [
        for (final time in times)
          if (!done.any((s) => s.date == time)) time,
      ];
      for (final slot in done.where((s) => !times.contains(s.date))) {
        if (openTimes.isEmpty) break;
        await db.updatePlannedInfusion(
          slot.copyWith(date: openTimes.removeAt(0)),
        );
      }

      // An intake still due today stays due, even if its new time is already
      // over; the sync only plans what is ahead.
      final due = open.where((s) => s.date.isBefore(now)).length;
      final passed = [
        for (final time in openTimes)
          if (time.isBefore(now)) time,
      ];
      for (final time in passed.reversed.take(due)) {
        await db.insertPlannedSlotIfMissing(
          scheduleId: schedule.id,
          date: time,
          medicationId: schedule.medicationId,
          dosage: schedule.dosage,
        );
      }
      return [for (final s in open) s.id];
    });
    for (final id in removed) {
      try {
        await NotificationService().cancelTreatmentReminders(id);
      } catch (_) {
        // Best-effort: the next sync sweeps what is left.
      }
    }
  }

  /// Takes [treatment] off the list without a diary entry. [note] records why.
  Future<void> skipTreatment(PlannedInfusion treatment, String note) async {
    await db.skipPlannedInfusion(treatment.id, note);
    await _clearReminders(treatment.id);
  }

  /// Removes an appointment that no schedule plans, with its reminders.
  Future<void> deleteTreatment(int treatmentId) async {
    await db.deletePlannedInfusion(treatmentId);
    await _clearReminders(treatmentId);
  }

  /// Puts a skipped [treatment] back on the list as it was.
  Future<void> restoreTreatment(PlannedInfusion treatment) async {
    await db.updatePlannedInfusion(treatment);
    await _registerReminders();
  }

  Future<void> _registerReminders() async {
    try {
      await syncPlannedInfusions();
    } catch (e) {
      debugPrint('SchedulerService: registering reminders failed: $e');
    }
  }

  /// Moves this one [treatment] to [date]. The intake of a schedule is closed
  /// and replaced by an appointment: the schedule would otherwise plan the old
  /// time again with the next sync.
  Future<void> moveTreatment(
    PlannedInfusion treatment,
    DateTime date,
    String note,
  ) async {
    if (treatment.scheduleId == null) {
      await db.updatePlannedInfusion(treatment.copyWith(date: date));
    } else {
      await db.transaction(() async {
        await db.skipPlannedInfusion(treatment.id, note);
        await db.insertPlannedInfusion(
          PlannedInfusionsCompanion.insert(
            date: date,
            medicationId: treatment.medicationId,
            dosage: treatment.dosage,
          ),
        );
      });
    }
    await _clearReminders(treatment.id);
    await _registerReminders();
  }

  /// The change itself is saved by then; a reminder that could not be
  /// cancelled is caught by the next sweep and must not look like a failure.
  Future<void> _clearReminders(int treatmentId) async {
    try {
      await NotificationService().cancelTreatmentReminders(treatmentId);
      await checkMissedTreatments();
    } catch (e) {
      debugPrint('SchedulerService: clearing reminders failed: $e');
    }
  }

  /// Marks a planned treatment as done and clears everything the OS still
  /// holds for it: its own reminder block plus the "Verpasste Einnahmen"
  /// summary.
  ///
  /// Refreshing the summary here is what makes an in-app confirmation actually
  /// silence the notification. It is a plain `show()` notification that only
  /// gets recomputed by [checkMissedTreatments] — on startup, in the periodic
  /// background sync and in the backup worker. On iOS none of those run while
  /// the app is in the foreground (the background service's periodic timer is
  /// starved and `onIosBackground` is a no-op), so without this the stale
  /// "verpasst" banner sat in Notification Center until the next cold start.
  Future<void> completeTreatment(int treatmentId) async {
    await db.completePlannedInfusion(treatmentId);
    await _clearReminders(treatmentId);
  }

  /// Surfaces past-due Einnahmen that were never confirmed or skipped.
  /// Defensive fallback for cases where scheduled alarms get lost
  /// (e.g. after an OS update or boot before the BootReceiver runs).
  Future<void> checkMissedTreatments() async {
    final now = DateTime.now();
    final cutoff = now.subtract(const Duration(days: 7));

    final missed =
        await (db.select(db.plannedInfusions)
              ..where(
                (t) =>
                    t.date.isSmallerThanValue(now) &
                    t.date.isBiggerThanValue(cutoff) &
                    t.isCompleted.equals(false),
              )
              ..orderBy([(t) => OrderingTerm(expression: t.date)]))
            .get();

    if (missed.isEmpty) {
      await NotificationService().cancelMissedTreatmentsNotification();
      return;
    }

    final medIds = missed.map((t) => t.medicationId).toSet().toList();
    final meds = await (db.select(
      db.medications,
    )..where((m) => m.id.isIn(medIds))).get();
    final medNames = {for (final m in meds) m.id: m.name};

    // No BuildContext in reach — this also runs from the periodic background
    // sync — so the locale is resolved the same way the UI resolves it.
    final locale = await LocaleProvider.resolveForBackground();
    final l10n = lookupAppLocalizations(locale);
    final items = missed
        .map(
          (t) =>
              '${AppDateFormat.dayMonthTimeIn(locale.toLanguageTag(), t.date)} – '
              '${medNames[t.medicationId] ?? l10n.medicationFallbackName}',
        )
        .toList();

    await NotificationService().showMissedTreatmentsNotification(items);
  }

  /// Syncs if the phone has changed its time zone since the last sync.
  Future<void> syncAfterTimeZoneChange() async {
    if (await PlanTimeZone(db).hasChanged()) await syncPlannedInfusions();
  }

  /// Every intake of [schedule] from [start] (a midnight) up to [end].
  static List<DateTime> datesFor(
    InfusionSchedule schedule,
    DateTime start,
    DateTime end,
  ) {
    List<DateTime> dates = [];
    // Ensure we start from midnight of the set start date
    DateTime current = DateTime(
      schedule.startDate.year,
      schedule.startDate.month,
      schedule.startDate.day,
    );

    // Safety check to prevent infinite loops
    int iterations = 0;
    const int maxIterations = 5000;

    while (current.isBefore(end) && iterations < maxIterations) {
      iterations++;

      // Only include if date is not in the past relative to 'start' (today)
      final bool isTooOld = current.isBefore(start);

      if (!isTooOld) {
        bool matches = false;
        switch (schedule.frequencyType) {
          case 'daily':
          case 'interval':
          case 'weekly':
            matches = true;
            break;
          case 'weekdays':
            final weekdays =
                schedule.selectedWeekdays
                    ?.split(',')
                    .map(int.tryParse)
                    .whereType<int>()
                    .toList() ??
                [];
            if (weekdays.contains(current.weekday)) {
              matches = true;
            }
            break;
        }
        if (matches) {
          // Add entries for each intake time if specified, otherwise just midnight
          if (schedule.intakeTimes != null &&
              schedule.intakeTimes!.isNotEmpty) {
            final times = schedule.intakeTimes!.split(',');
            for (final tStr in times) {
              final parts = tStr.trim().split(':');
              if (parts.length == 2) {
                final hh = int.tryParse(parts[0]) ?? 8;
                final mm = int.tryParse(parts[1]) ?? 0;
                dates.add(
                  DateTime(current.year, current.month, current.day, hh, mm),
                );
              }
            }
          } else {
            dates.add(current);
          }
        }
      }

      // Increment logic - using DateTime constructor is safer for DST transitions than Duration(days: X)
      switch (schedule.frequencyType) {
        case 'daily':
        case 'weekdays':
          current = DateTime(current.year, current.month, current.day + 1);
          break;
        case 'interval':
          final interval = schedule.safeInterval;
          current = DateTime(
            current.year,
            current.month,
            current.day + interval,
          );
          break;
        case 'weekly':
          final weeks = schedule.safeInterval;
          current = DateTime(
            current.year,
            current.month,
            current.day + (7 * weeks),
          );
          break;
        default:
          return dates;
      }
    }
    return dates;
  }
}
