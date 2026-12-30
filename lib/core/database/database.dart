import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:rxdart/rxdart.dart';
import '../../features/settings/services/backup_service.dart';
import 'connection/connection.dart' as c;

part 'database.g.dart';

enum MedicationType { infusion, pill }

class Medications extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  TextColumn get dosage => text().withDefault(const Constant(''))();
  TextColumn get pzn => text().nullable()();
  RealColumn get stock => real().withDefault(const Constant(0.0))();
  RealColumn get minStock => real().withDefault(const Constant(0.0))();
  TextColumn get unit =>
      text().withLength(min: 1, max: 20)(); // e.g., "Flasche", "ml", "Stk"
  IntColumn get type => intEnum<MedicationType>().withDefault(
    const Constant(0),
  )(); // default infusion
  RealColumn get packageSize => real().withDefault(const Constant(1.0))();
  BoolColumn get trackBatchNumber =>
      boolean().withDefault(const Constant(true))();
  BoolColumn get trackWeight => boolean().withDefault(const Constant(true))();
  BoolColumn get useTimer => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get discontinuedAt => dateTime().nullable()();
}

class Accessories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  RealColumn get stock => real().withDefault(const Constant(0.0))();
  RealColumn get minStock => real().withDefault(const Constant(0.0))();
  TextColumn get unit =>
      text().withLength(min: 1, max: 20)(); // e.g., "Stk", "Pack"
  RealColumn get packageSize => real().withDefault(const Constant(1.0))();
}

class InfusionLog extends Table {
  IntColumn get id => integer().autoIncrement()();
  DateTimeColumn get date => dateTime()();
  IntColumn get medicationId => integer().references(Medications, #id)();
  RealColumn get dosage => real()();
  TextColumn get batchNumber => text().nullable()();
  TextColumn get notes => text().nullable()();
  RealColumn get bodyWeight => real().nullable()();
  TextColumn get photoPath => text().nullable()();
}

class MedicationAccessories extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get medicationId => integer().references(Medications, #id)();
  IntColumn get accessoryId => integer().references(Accessories, #id)();
  RealColumn get defaultQuantity => real().withDefault(const Constant(1.0))();
  BoolColumn get isMandatory => boolean().withDefault(const Constant(false))();
}

class PlannedInfusions extends Table {
  IntColumn get id => integer().autoIncrement()();
  DateTimeColumn get date => dateTime()();
  IntColumn get medicationId => integer().references(Medications, #id)();
  RealColumn get dosage => real()();
  TextColumn get notes => text().nullable()();
  BoolColumn get isCompleted => boolean().withDefault(const Constant(false))();
  IntColumn get scheduleId =>
      integer().nullable().references(InfusionSchedules, #id)();
  RealColumn get bodyWeight => real().nullable()();
}

class InfusionSchedules extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get medicationId => integer().references(Medications, #id)();
  RealColumn get dosage => real()();
  TextColumn get frequencyType =>
      text()(); // 'daily', 'interval', 'weekly', 'weekdays'
  IntColumn get intervalValue => integer()
      .nullable()(); // for 'interval' and 'weekly' (e.g., every 2 weeks)
  TextColumn get selectedWeekdays =>
      text().nullable()(); // comma separated: '1,3,5'
  DateTimeColumn get startDate => dateTime()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  TextColumn get intakeTimes =>
      text().nullable()(); // comma separated: '08:00,20:00'
}

/// Older builds accepted an interval of 0 (or less) for `interval` and
/// `weekly` schedules. Such a value stalls the scheduler's date loop and
/// divides the daily requirement by zero, so every consumer treats it as 1.
extension InfusionScheduleInterval on InfusionSchedule {
  int get safeInterval {
    final value = intervalValue;
    return value == null || value < 1 ? 1 : value;
  }
}

class PendingOrders extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get medicationId => integer().references(Medications, #id)();
  RealColumn get medicationQty => real()();
  DateTimeColumn get deliveryDate => dateTime().nullable()();
  BoolColumn get isConfirmed => boolean().withDefault(const Constant(false))();

  /// When the order was confirmed as delivered. The delivery date is optional
  /// ("Gleich nach Bestätigung" in the wizard), and without this the diary had
  /// no date at all to place such an order by.
  DateTimeColumn get confirmedAt => dateTime().nullable()();
}

class PendingOrderItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get orderId => integer().references(PendingOrders, #id)();
  IntColumn get medicationId =>
      integer().nullable().references(Medications, #id)();
  IntColumn get accessoryId =>
      integer().nullable().references(Accessories, #id)();
  RealColumn get quantity => real()();
}

class DiaryEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  DateTimeColumn get date => dateTime()();

  // Vitals
  RealColumn get systolicBP => real().nullable()();
  RealColumn get diastolicBP => real().nullable()();
  IntColumn get heartRate => integer().nullable()();
  RealColumn get temperature => real().nullable()();
  RealColumn get weight => real().nullable()();

  // CIDP Symptoms
  IntColumn get strengthScore => integer().nullable()(); // Kraft
  IntColumn get sensoryScore => integer().nullable()(); // Gefühl
  IntColumn get fatigueScore => integer().nullable()(); // Erschöpfung
  IntColumn get painScore => integer().nullable()(); // Schmerzen
  IntColumn get balanceScore => integer().nullable()(); // Gleichgewicht

  TextColumn get notes => text().nullable()();
}

/// The time zone the planned intakes were calculated for; a single row.
///
/// Dates are stored as points in time, but "every day at 08:00" means the
/// clock on the wall. Without knowing the zone they were planned in, they
/// cannot be moved when the patient travels. It lives in the database rather
/// than in the preferences so that it changes together with the dates, and so
/// that a backup restored in another country still carries it.
class PlanningZones extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text()();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(
  tables: [
    Medications,
    Accessories,
    InfusionLog,
    MedicationAccessories,
    PlannedInfusions,
    InfusionSchedules,
    PendingOrders,
    PendingOrderItems,
    DiaryEntries,
    PlanningZones,
  ],
)
class AppDatabase extends _$AppDatabase {
  static final AppDatabase _instance = AppDatabase._internal();
  static AppDatabase? _testInstance;

  factory AppDatabase() => _testInstance ?? _instance;

  AppDatabase._internal() : super(_openConnection()) {
    _setupAutoBackup();
  }

  /// Opens the schema on [executor] (typically `NativeDatabase.memory()`) and
  /// makes it what `AppDatabase()` returns until [resetForTesting] is called.
  ///
  /// The auto-backup listener is not installed: tests must never reach for
  /// the platform backup plumbing. Test-only — production code always goes
  /// through the singleton.
  @visibleForTesting
  AppDatabase.forTesting(super.executor) {
    _testInstance = this;
  }

  /// Closes the instance installed by [AppDatabase.forTesting] and restores
  /// the production singleton for whatever runs next.
  @visibleForTesting
  static Future<void> resetForTesting() async {
    final db = _testInstance;
    _testInstance = null;
    await db?.close();
  }

  void _setupAutoBackup() {
    // Listen to all table updates and trigger backup with debounce
    tableUpdates().debounceTime(const Duration(seconds: 30)).listen((updates) {
      if (updates.isNotEmpty) {
        BackupService().autoBackup();
      }
    });
  }

  @override
  int get schemaVersion => 15; // 15: PlanningZones

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(infusionSchedules);
        await m.addColumn(plannedInfusions, plannedInfusions.scheduleId);
      }
      if (from < 3) {
        await m.addColumn(medications, medications.type);
        // `createTable` always creates the *current* shape of a table, so a
        // column may only be added to tables that existed before this upgrade
        // — coming from version 1, the step above already created it.
        if (from >= 2) {
          await m.addColumn(infusionSchedules, infusionSchedules.intakeTimes);
        }
      }
      if (to >= 4 && from < 4) {
        await m.addColumn(infusionLog, infusionLog.bodyWeight);
        await m.addColumn(plannedInfusions, plannedInfusions.bodyWeight);
      }
      if (to >= 5 && from < 5) {
        await m.createTable(pendingOrders);
      }
      if (to >= 6 && from < 6) {
        await m.createTable(pendingOrderItems);
      }
      if (to >= 7 && from < 7) {
        await m.addColumn(medications, medications.packageSize);
        await m.addColumn(accessories, accessories.packageSize);
      }
      if (to >= 9 && from < 9) {
        await m.addColumn(medications, medications.trackBatchNumber);
        await m.addColumn(medications, medications.trackWeight);
        await m.addColumn(medications, medications.useTimer);
      }
      if (to >= 10 && from < 10) {
        await m.addColumn(
          medicationAccessories,
          medicationAccessories.isMandatory,
        );
      }
      if (to >= 11 && from < 11) {
        // SQLite doesn't allow adding a NOT NULL column with a non-constant default (like CURRENT_TIMESTAMP)
        // via ALTER TABLE. We'll add it with a constant timestamp (current time) instead.
        final nowTs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        await customStatement(
          'ALTER TABLE medications ADD COLUMN created_at INTEGER NOT NULL DEFAULT $nowTs',
        );
        await m.addColumn(medications, medications.discontinuedAt);
      }
      if (to >= 12 && from < 12) {
        await m.addColumn(medications, medications.dosage);
        await m.addColumn(infusionLog, infusionLog.photoPath);
      }
      if (to >= 13 && from < 13) {
        await m.addColumn(accessories, accessories.minStock);
      }
      if (to >= 14 && from < 14) {
        // Before version 5 the table did not exist, and the version 5 step has
        // just created it with this column in place (see the note above).
        if (from >= 5) {
          await m.addColumn(pendingOrders, pendingOrders.confirmedAt);
        }
        // Orders that carry a delivery date: that date *is* when they arrived.
        await customStatement(
          'UPDATE pending_orders SET confirmed_at = delivery_date '
          'WHERE is_confirmed = 1 AND delivery_date IS NOT NULL',
        );
        // Orders confirmed without a delivery date have no recorded time at
        // all. Ids are assigned in creation order, so the newest delivery date
        // among earlier orders is the best available lower bound — it puts them
        // back in a plausible spot instead of at one end of the diary. Rows
        // with no earlier dated order stay null and sort last.
        await customStatement(
          'UPDATE pending_orders SET confirmed_at = ('
          '  SELECT MAX(p2.delivery_date) FROM pending_orders p2'
          '  WHERE p2.id < pending_orders.id AND p2.delivery_date IS NOT NULL'
          ') WHERE is_confirmed = 1 AND delivery_date IS NULL AND confirmed_at IS NULL',
        );
      }
      if (to >= 15 && from < 15) {
        // Stays empty: the next sync records the zone the phone is in.
        await m.createTable(planningZones);
      }
    },
  );

  /// Writes a consistent copy of the database to [path], which must not exist
  /// yet. Safe while other connections are writing.
  Future<void> writeSnapshot(String path) =>
      customStatement('VACUUM INTO ?', [path]);

  // Medications
  Future<List<Medication>> getAllActiveMedications() =>
      (select(medications)..where((t) => t.discontinuedAt.isNull())).get();
  Stream<List<Medication>> watchActiveMedications() =>
      (select(medications)..where((t) => t.discontinuedAt.isNull())).watch();
  Stream<List<Medication>> watchDiscontinuedMedications() =>
      (select(medications)..where((t) => t.discontinuedAt.isNotNull())).watch();
  Future<List<Medication>> getAllMedications() => select(medications).get();
  Stream<List<Medication>> watchAllMedications() => select(medications).watch();
  Future<int> insertMedication(MedicationsCompanion med) =>
      into(medications).insert(med);
  Future updateMedication(Medication med) => update(medications).replace(med);
  Future deleteMedication(Medication med) async {
    // Foreign keys are not enforced, so deleting only the medication row would
    // leave orphaned schedules, planned infusions, supply links and orders
    // behind. Clean them up too: orphaned reminders keep firing forever,
    // orphaned supply links hide those supplies from the inventory, and an
    // orphaned open order is invisible on the dashboard yet keeps its supplies
    // out of the low-stock warning for good. Infusion logs are deliberately
    // kept — they are the patient's medical history.
    await transaction(() async {
      await (delete(
        plannedInfusions,
      )..where((t) => t.medicationId.equals(med.id))).go();
      await (delete(
        infusionSchedules,
      )..where((t) => t.medicationId.equals(med.id))).go();
      await (delete(
        medicationAccessories,
      )..where((t) => t.medicationId.equals(med.id))).go();
      final orders = await (select(
        pendingOrders,
      )..where((t) => t.medicationId.equals(med.id))).get();
      final orderIds = orders.map((o) => o.id).toList();
      if (orderIds.isNotEmpty) {
        await (delete(
          pendingOrderItems,
        )..where((t) => t.orderId.isIn(orderIds))).go();
      }
      await (delete(
        pendingOrderItems,
      )..where((t) => t.medicationId.equals(med.id))).go();
      await (delete(
        pendingOrders,
      )..where((t) => t.medicationId.equals(med.id))).go();
      await delete(medications).delete(med);
    });
  }

  /// All planned infusions for a medication (used to cancel their reminders
  /// before the rows are removed on discontinue/delete).
  Future<List<PlannedInfusion>> getPlannedInfusionsForMedication(int medId) =>
      (select(
        plannedInfusions,
      )..where((t) => t.medicationId.equals(medId))).get();

  // Accessories
  Future<List<Accessory>> getAllAccessories() => select(accessories).get();
  Stream<List<Accessory>> watchAllAccessories() => select(accessories).watch();
  Future<int> insertAccessory(AccessoriesCompanion acc) =>
      into(accessories).insert(acc);
  Future updateAccessory(Accessory acc) => update(accessories).replace(acc);
  Future deleteAccessory(Accessory acc) async {
    // Same story as deleteMedication: without foreign keys a dangling supply
    // link makes the next infusion log throw mid-transaction and lose the
    // infusion, and a dangling order item keeps the supply "on order" forever.
    await transaction(() async {
      await (delete(
        medicationAccessories,
      )..where((t) => t.accessoryId.equals(acc.id))).go();
      await (delete(
        pendingOrderItems,
      )..where((t) => t.accessoryId.equals(acc.id))).go();
      await delete(accessories).delete(acc);
    });
  }

  // Infusions
  Stream<List<InfusionLogData>> watchInfusionLogs() =>
      (select(infusionLog)..orderBy([
            (t) => OrderingTerm(expression: t.date, mode: OrderingMode.desc),
          ]))
          .watch();
  Future<int> insertInfusionLog(InfusionLogCompanion log) =>
      into(infusionLog).insert(log);
  Future deleteInfusionLog(int id) =>
      (delete(infusionLog)..where((t) => t.id.equals(id))).go();
  Future updateInfusionLog(InfusionLogData log) =>
      update(infusionLog).replace(log);

  // Medication - Accessory Link (BOM)
  Future<List<MedicationAccessory>> getAccessoriesForMedication(int medId) =>
      (select(
        medicationAccessories,
      )..where((t) => t.medicationId.equals(medId))).get();
  Stream<List<MedicationAccessory>> watchAccessoriesForMedication(int medId) =>
      (select(
        medicationAccessories,
      )..where((t) => t.medicationId.equals(medId))).watch();
  Future<int> insertMedicationAccessory(MedicationAccessoriesCompanion entry) =>
      into(medicationAccessories).insert(entry);
  Future<List<MedicationAccessory>> getAllMedicationAccessories() =>
      select(medicationAccessories).get();
  Stream<List<MedicationAccessory>> watchAllMedicationAccessories() =>
      select(medicationAccessories).watch();
  Future updateMedicationAccessory(MedicationAccessory entry) =>
      update(medicationAccessories).replace(entry);

  // Planned Infusions / Treatments
  Stream<List<PlannedInfusion>> watchPlannedInfusions() =>
      (select(plannedInfusions)
            ..where((t) => t.isCompleted.equals(false))
            ..orderBy([(t) => OrderingTerm(expression: t.date)]))
          .watch();

  Stream<List<PlannedInfusion>> watchTodayPlannedTreatments() =>
      watchUpcomingPlannedTreatments(24);

  Stream<List<PlannedInfusion>> watchPlannedTreatmentsRange({
    required int daysBack,
    required int daysForward,
  }) {
    final now = DateTime.now();
    final startRange = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: daysBack));
    final endRange = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(Duration(days: daysForward + 1));

    return (select(plannedInfusions)
          ..where(
            (t) =>
                t.date.isBetweenValues(startRange, endRange) &
                t.isCompleted.equals(false),
          )
          ..orderBy([(t) => OrderingTerm(expression: t.date)]))
        .watch();
  }

  Stream<List<PlannedInfusion>> watchUpcomingPlannedTreatments(int hours) {
    final now = DateTime.now();
    final endRange = now.add(Duration(hours: hours));

    return (select(plannedInfusions)
          ..where(
            (t) =>
                t.date.isBetweenValues(
                  now.subtract(const Duration(hours: 12)),
                  endRange,
                ) &
                t.isCompleted.equals(false),
          )
          ..orderBy([(t) => OrderingTerm(expression: t.date)]))
        .watch()
        .map((list) {
          // Filter: for each scheduleId, only keep the first occurrence (next one)
          // items without scheduleId (manual appointments) are always included
          final Map<int, PlannedInfusion> nextPerSchedule = {};
          final List<PlannedInfusion> results = [];

          for (var item in list) {
            if (item.scheduleId == null) {
              results.add(item);
            } else {
              if (!nextPerSchedule.containsKey(item.scheduleId)) {
                nextPerSchedule[item.scheduleId!] = item;
                results.add(item);
              }
            }
          }
          return results;
        });
  }

  /// Plans an intake for [scheduleId] at [date] unless that slot is already
  /// taken. The check and the insert are one SQL statement, so two syncs that
  /// overlap — app and background isolate each have their own connection —
  /// cannot both create the slot.
  Future<void> insertPlannedSlotIfMissing({
    required int scheduleId,
    required DateTime date,
    required int medicationId,
    required double dosage,
  }) => customUpdate(
    'INSERT INTO planned_infusions '
    '(date, medication_id, dosage, schedule_id, is_completed) '
    'SELECT ?1, ?2, ?3, ?4, 0 WHERE NOT EXISTS ('
    '  SELECT 1 FROM planned_infusions WHERE schedule_id = ?4 AND date = ?1'
    ')',
    variables: [
      Variable.withDateTime(date),
      Variable.withInt(medicationId),
      Variable.withReal(dosage),
      Variable.withInt(scheduleId),
    ],
    updates: {plannedInfusions},
    updateKind: UpdateKind.insert,
  );

  /// The zone the planned intakes were calculated for, or null before the
  /// first sync.
  Future<String?> getPlanningZone() async =>
      (await select(planningZones).getSingleOrNull())?.name;

  /// Records that the plan now follows [zone]. If it followed another one,
  /// every scheduled intake and every schedule start is moved with [move],
  /// which gets the stored date and the previous zone and returns the same
  /// wall-clock time in the new one. Appointments made by hand stay put.
  Future<void> movePlanToZone(
    String zone,
    DateTime Function(DateTime date, String from) move,
  ) => transaction(() async {
    // Writing first takes the write lock. Were it to read first, the app and
    // the background isolate could both see the old zone and move twice.
    await into(planningZones).insert(
      PlanningZonesCompanion.insert(id: const Value(1), name: zone),
      mode: InsertMode.insertOrIgnore,
    );
    final from = await getPlanningZone();
    if (from == null || from == zone) return;

    // Older intakes no longer matter; a week is as far back as the reminder
    // about missed ones looks. Confirmed ones move too, or the sync would
    // plan today's dose a second time.
    final since = DateTime.now().subtract(const Duration(days: 8));
    final planned =
        await (select(plannedInfusions)..where(
              (t) => t.scheduleId.isNotNull() & t.date.isBiggerThanValue(since),
            ))
            .get();
    for (final intake in planned) {
      await (update(
        plannedInfusions,
      )..where((t) => t.id.equals(intake.id))).write(
        PlannedInfusionsCompanion(date: Value(move(intake.date, from))),
      );
    }
    for (final schedule in await select(infusionSchedules).get()) {
      await (update(
        infusionSchedules,
      )..where((t) => t.id.equals(schedule.id))).write(
        InfusionSchedulesCompanion(
          startDate: Value(move(schedule.startDate, from)),
        ),
      );
    }
    await update(
      planningZones,
    ).write(PlanningZonesCompanion(name: Value(zone)));
  });

  /// Removes open intakes that occupy the same slot of the same schedule as
  /// another one — left behind by overlapping syncs in earlier builds. A
  /// confirmed intake always wins over an open one, otherwise the oldest row
  /// stays. Returns the removed ids so their reminders can be cancelled.
  Future<List<int>> dedupePlannedSlots() async {
    final rows = await customSelect(
      'SELECT p.id FROM planned_infusions p '
      'WHERE p.is_completed = 0 AND p.schedule_id IS NOT NULL AND EXISTS ('
      '  SELECT 1 FROM planned_infusions q '
      '  WHERE q.schedule_id = p.schedule_id AND q.date = p.date '
      '  AND q.id <> p.id AND (q.is_completed = 1 OR q.id < p.id)'
      ')',
      readsFrom: {plannedInfusions},
    ).get();
    final ids = rows.map((r) => r.read<int>('id')).toList();
    if (ids.isNotEmpty) {
      await (delete(plannedInfusions)..where((t) => t.id.isIn(ids))).go();
    }
    return ids;
  }

  Future<int> insertPlannedInfusion(PlannedInfusionsCompanion entry) =>
      into(plannedInfusions).insert(entry);
  Future completePlannedInfusion(int id) =>
      (update(plannedInfusions)..where((t) => t.id.equals(id))).write(
        const PlannedInfusionsCompanion(isCompleted: Value(true)),
      );

  /// Marks an open intake as done without a diary entry, with [note] saying
  /// why. One that is already done stays as it is.
  Future<void> skipPlannedInfusion(int id, String note) =>
      transaction(() async {
        final intake = await (select(
          plannedInfusions,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (intake == null || intake.isCompleted) return;
        await updatePlannedInfusion(
          intake.copyWith(
            isCompleted: true,
            notes: Value('${intake.notes ?? ''} $note'.trim()),
          ),
        );
      });

  /// The open intake of [medicationId] an infusion given at [date] most likely
  /// belongs to: the nearest one of that day, otherwise the nearest one within
  /// three days either way.
  Future<PlannedInfusion?> findOpenIntakeNear(
    int medicationId,
    DateTime date,
  ) async {
    final open =
        await (select(plannedInfusions)..where(
              (t) =>
                  t.medicationId.equals(medicationId) &
                  t.isCompleted.equals(false) &
                  t.date.isBetweenValues(
                    DateTime(date.year, date.month, date.day - 3),
                    DateTime(date.year, date.month, date.day + 4),
                  ),
            ))
            .get();
    bool sameDay(PlannedInfusion p) =>
        p.date.year == date.year &&
        p.date.month == date.month &&
        p.date.day == date.day;
    final today = open.where(sameDay).toList();
    final candidates = today.isEmpty ? open : today;
    if (candidates.isEmpty) return null;
    Duration distance(PlannedInfusion p) => p.date.difference(date).abs();
    return candidates.reduce((a, b) => distance(b) < distance(a) ? b : a);
  }

  /// The dose all active schedules of [medicationId] agree on, or null.
  Future<double?> usualDose(int medicationId) async {
    final doses = {
      for (final schedule in await getAllActiveSchedules())
        if (schedule.medicationId == medicationId) schedule.dosage,
    };
    return doses.length == 1 ? doses.single : null;
  }

  Future deletePlannedInfusionsForSchedule(int scheduleId) =>
      (delete(plannedInfusions)..where(
            (t) =>
                t.scheduleId.equals(scheduleId) & t.isCompleted.equals(false),
          ))
          .go();
  Future deletePlannedInfusion(int id) =>
      (delete(plannedInfusions)..where((t) => t.id.equals(id))).go();
  Future updatePlannedInfusion(PlannedInfusion entry) =>
      update(plannedInfusions).replace(entry);

  Future deleteIncompletePlannedInfusionsBefore(DateTime date) =>
      (delete(plannedInfusions)..where(
            (t) =>
                t.date.isSmallerThan(Constant(date)) &
                t.isCompleted.equals(false),
          ))
          .go();

  /// Removes planned infusions that reference a medication which no longer
  /// exists. These orphans can appear after a restore where the backup
  /// pointed at a medication absent from the restored state — on the
  /// dashboard they show up as actionless date-only rows that can neither be
  /// confirmed nor removed. Returns the number of deleted rows.
  Future<int> deleteOrphanedPlannedInfusions() async {
    final meds = await select(medications).get();
    final medIds = meds.map((m) => m.id).toList();
    if (medIds.isEmpty) {
      // No medications at all -> every planned infusion is orphaned.
      return delete(plannedInfusions).go();
    }
    return (delete(
      plannedInfusions,
    )..where((t) => t.medicationId.isNotIn(medIds))).go();
  }

  /// Removes schedules whose medication no longer exists (e.g. after a restore
  /// referencing an absent medication). Such schedules can never produce valid
  /// planned infusions and would otherwise keep regenerating orphaned entries
  /// on every sync. Returns the number of deleted rows.
  Future<int> deleteOrphanedSchedules() async {
    final meds = await select(medications).get();
    final medIds = meds.map((m) => m.id).toList();
    if (medIds.isEmpty) {
      // No medications at all -> every schedule is orphaned.
      return delete(infusionSchedules).go();
    }
    return (delete(
      infusionSchedules,
    )..where((t) => t.medicationId.isNotIn(medIds))).go();
  }

  /// Removes supply links and open orders whose medication or supply no longer
  /// exists. Earlier builds left such rows behind on every delete; a dangling
  /// link hides the supply from the inventory and makes logging an infusion
  /// throw, and a dangling order is invisible on the dashboard yet keeps its
  /// supplies out of the low-stock warning for good. Returns the number of
  /// deleted rows.
  Future<int> deleteOrphanedLinksAndOrders() async {
    final medIds = (await select(medications).get()).map((m) => m.id).toSet();
    final accIds = (await select(accessories).get()).map((a) => a.id).toSet();

    final links = await select(medicationAccessories).get();
    final orphanLinkIds = links
        .where(
          (l) =>
              !medIds.contains(l.medicationId) ||
              !accIds.contains(l.accessoryId),
        )
        .map((l) => l.id)
        .toList();

    final orders = await select(pendingOrders).get();
    final orphanOrderIds = orders
        .where((o) => !medIds.contains(o.medicationId))
        .map((o) => o.id)
        .toList();

    final items = await select(pendingOrderItems).get();
    final orphanItemIds = items
        .where(
          (i) =>
              orphanOrderIds.contains(i.orderId) ||
              (i.medicationId != null && !medIds.contains(i.medicationId)) ||
              (i.accessoryId != null && !accIds.contains(i.accessoryId)),
        )
        .map((i) => i.id)
        .toList();

    var removed = 0;
    if (orphanLinkIds.isNotEmpty) {
      removed += await (delete(
        medicationAccessories,
      )..where((t) => t.id.isIn(orphanLinkIds))).go();
    }
    if (orphanItemIds.isNotEmpty) {
      removed += await (delete(
        pendingOrderItems,
      )..where((t) => t.id.isIn(orphanItemIds))).go();
    }
    if (orphanOrderIds.isNotEmpty) {
      removed += await (delete(
        pendingOrders,
      )..where((t) => t.id.isIn(orphanOrderIds))).go();
    }
    return removed;
  }

  // Schedules
  Stream<List<InfusionSchedule>> watchSchedules() =>
      select(infusionSchedules).watch();
  Future<List<InfusionSchedule>> getAllActiveSchedules() =>
      (select(infusionSchedules)..where((t) => t.isActive.equals(true))).get();
  Future<int> insertSchedule(InfusionSchedulesCompanion entry) =>
      into(infusionSchedules).insert(entry);
  Future deleteSchedule(int id) =>
      (delete(infusionSchedules)..where((t) => t.id.equals(id))).go();
  Future updateSchedule(InfusionSchedule schedule) =>
      update(infusionSchedules).replace(schedule);

  /// Removes exact-duplicate active schedules left behind by the old
  /// double-tap-on-"Zeitplan aktivieren" bug, keeping the lowest id of each
  /// identical group. Two schedules are duplicates only when every defining
  /// field matches, so legitimately distinct schedules (different times, doses,
  /// frequencies) are never touched. Deletes the extras and their planned
  /// infusions in a transaction and returns the planned-infusion ids whose OS
  /// reminders should now be cancelled.
  Future<List<int>> dedupeActiveSchedules() async {
    final schedules = await getAllActiveSchedules();
    final Map<String, InfusionSchedule> kept = {};
    final List<int> removedScheduleIds = [];

    for (final s in schedules) {
      final key = [
        s.medicationId,
        s.dosage,
        s.frequencyType,
        s.intervalValue,
        s.selectedWeekdays,
        s.startDate.toIso8601String(),
        s.intakeTimes,
      ].join('|');

      final existing = kept[key];
      if (existing == null) {
        kept[key] = s;
      } else if (s.id < existing.id) {
        removedScheduleIds.add(existing.id);
        kept[key] = s;
      } else {
        removedScheduleIds.add(s.id);
      }
    }

    if (removedScheduleIds.isEmpty) return const [];

    final planned = await (select(
      plannedInfusions,
    )..where((t) => t.scheduleId.isIn(removedScheduleIds))).get();
    final reminderIds = planned.map((p) => p.id).toList();

    await transaction(() async {
      await (delete(
        plannedInfusions,
      )..where((t) => t.scheduleId.isIn(removedScheduleIds))).go();
      await (delete(
        infusionSchedules,
      )..where((t) => t.id.isIn(removedScheduleIds))).go();
    });

    return reminderIds;
  }

  // Pending Orders
  Stream<List<PendingOrder>> watchPendingOrders() =>
      (select(pendingOrders)
            ..where((t) => t.isConfirmed.equals(false))
            ..orderBy([(t) => OrderingTerm(expression: t.deliveryDate)]))
          .watch();
  Stream<List<PendingOrder>> watchConfirmedOrders() =>
      (select(pendingOrders)
            ..where((t) => t.isConfirmed.equals(true))
            ..orderBy([
              (t) => OrderingTerm(
                expression: t.deliveryDate,
                mode: OrderingMode.desc,
              ),
            ]))
          .watch();
  Future<int> insertPendingOrder(PendingOrdersCompanion entry) =>
      into(pendingOrders).insert(entry);
  Future deletePendingOrder(int id) =>
      (delete(pendingOrders)..where((t) => t.id.equals(id))).go();
  Future updatePendingOrder(PendingOrder entry) =>
      update(pendingOrders).replace(entry);

  Future<int> insertPendingOrderItem(PendingOrderItemsCompanion entry) =>
      into(pendingOrderItems).insert(entry);
  Future<List<PendingOrderItem>> getPendingOrderItems(int orderId) => (select(
    pendingOrderItems,
  )..where((t) => t.orderId.equals(orderId))).get();
  Stream<List<PendingOrderItem>> watchAllPendingOrderItems() {
    return (select(pendingOrderItems).join([
      innerJoin(
        pendingOrders,
        pendingOrders.id.equalsExp(pendingOrderItems.orderId),
      ),
    ])..where(pendingOrders.isConfirmed.equals(false))).watch().map(
      (rows) => rows.map((row) => row.readTable(pendingOrderItems)).toList(),
    );
  }

  Future confirmOrder(int orderId) async {
    final items = await getPendingOrderItems(orderId);

    await transaction(() async {
      for (var item in items) {
        if (item.medicationId != null) {
          final med = await (select(
            medications,
          )..where((t) => t.id.equals(item.medicationId!))).getSingle();
          await update(
            medications,
          ).replace(med.copyWith(stock: med.stock + item.quantity));
        } else if (item.accessoryId != null) {
          final acc = await (select(
            accessories,
          )..where((t) => t.id.equals(item.accessoryId!))).getSingle();
          await update(
            accessories,
          ).replace(acc.copyWith(stock: acc.stock + item.quantity));
        }
      }
      await (update(pendingOrders)..where((t) => t.id.equals(orderId))).write(
        PendingOrdersCompanion(
          isConfirmed: const Value(true),
          confirmedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  // Diary Entries
  Stream<List<DiaryEntry>> watchDiaryEntries() =>
      (select(diaryEntries)..orderBy([
            (t) => OrderingTerm(expression: t.date, mode: OrderingMode.desc),
          ]))
          .watch();
  Future<int> insertDiaryEntry(DiaryEntriesCompanion entry) =>
      into(diaryEntries).insert(entry);
  Future updateDiaryEntry(DiaryEntry entry) =>
      update(diaryEntries).replace(entry);
  Future deleteDiaryEntry(int id) =>
      (delete(diaryEntries)..where((t) => t.id.equals(id))).go();

  Future discontinueMedication(int id) async {
    await transaction(() async {
      await (update(medications)..where((t) => t.id.equals(id))).write(
        MedicationsCompanion(discontinuedAt: Value(DateTime.now())),
      );
      // Also deactivate all schedules for this medication
      await (update(infusionSchedules)..where((t) => t.medicationId.equals(id)))
          .write(const InfusionSchedulesCompanion(isActive: Value(false)));
      // Delete upcoming planned infusions
      await (delete(plannedInfusions)..where(
            (t) => t.medicationId.equals(id) & t.isCompleted.equals(false),
          ))
          .go();
    });
  }

  Future reenrollMedication(int id) async {
    await transaction(() async {
      // `Value.absent()` means "leave the column alone", so this used to be a
      // silent no-op and a discontinued medication could never come back.
      await (update(medications)..where((t) => t.id.equals(id))).write(
        const MedicationsCompanion(discontinuedAt: Value(null)),
      );
      // Reactivate the schedules that discontinueMedication switched off,
      // otherwise the scheduler generates no appointments or reminders.
      await (update(infusionSchedules)..where((t) => t.medicationId.equals(id)))
          .write(const InfusionSchedulesCompanion(isActive: Value(true)));
    });
  }

  Future<List<InfusionLogData>> getConfirmedBestellungenHistory() async {
    // This is a helper for the history view
    return []; // Placeholder if needed, but I'll use raw streams in UI
  }

  /// Forces every currently active stream query on this connection to
  /// re-run against the on-disk database.
  ///
  /// Background isolates (iOS notification actions, the periodic
  /// BackgroundService sync) each instantiate their own `AppDatabase()`,
  /// which opens its own separate NativeDatabase connection to the same
  /// sqlite file. Drift only auto-notifies stream queries within the
  /// connection that performed the write, so a completion recorded from a
  /// notification action while the app was backgrounded is invisible to
  /// the UI's streams (e.g. the dashboard's upcoming-intake list) until
  /// something forces a fresh query. Call this when the app returns to the
  /// foreground so those writes show up immediately.
  void refreshLiveQueries() {
    markTablesUpdated(allTables.toSet());
  }
}

QueryExecutor _openConnection() => c.openConnection();
