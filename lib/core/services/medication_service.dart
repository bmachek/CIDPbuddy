import 'package:drift/drift.dart';
import '../database/database.dart';

class MedicationService {
  final AppDatabase db;
  MedicationService(this.db);

  Future<double> getDailyRequirement(int medicationId) async {
    final activeSchedules =
        await (db.select(db.infusionSchedules)..where(
              (t) =>
                  t.medicationId.equals(medicationId) & t.isActive.equals(true),
            ))
            .get();
    return dailyRequirement(activeSchedules);
  }

  /// Average consumption per day of [activeSchedules], which all have to
  /// belong to the same medication.
  static double dailyRequirement(Iterable<InfusionSchedule> activeSchedules) =>
      activeSchedules.fold(0, (sum, s) => sum + s.dosage * dailyIntakes(s));

  /// How often [s] is due per day on average, regardless of the dose.
  static double dailyIntakes(InfusionSchedule s) {
    final perDay =
        s.intakeTimes?.split(',').where((t) => t.isNotEmpty).length ?? 1;
    return switch (s.frequencyType) {
      'daily' => perDay.toDouble(),
      'interval' => perDay / s.safeInterval,
      'weekly' => perDay / (7 * s.safeInterval),
      'weekdays' =>
        perDay *
            (s.selectedWeekdays?.split(',').where((t) => t.isNotEmpty).length ??
                0) /
            7,
      _ => 0,
    };
  }

  /// How often [medicationId] is given per day, and how much each time.
  ///
  /// Supplies are used once per intake, not once per unit of medication.
  /// Without a schedule the latest logged dose stands in, and failing that a
  /// dose of one unit.
  Future<({double intakesPerDay, double dose})> intakePattern(
    int medicationId,
  ) async {
    final schedules = [
      for (final s in await db.getAllActiveSchedules())
        if (s.medicationId == medicationId) s,
    ];
    final intakes = schedules.fold<double>(
      0,
      (sum, s) => sum + dailyIntakes(s),
    );
    if (intakes > 0) {
      return (
        intakesPerDay: intakes,
        dose: dailyRequirement(schedules) / intakes,
      );
    }
    final last =
        await (db.select(db.infusionLog)
              ..where((t) => t.medicationId.equals(medicationId))
              ..orderBy([
                (t) =>
                    OrderingTerm(expression: t.date, mode: OrderingMode.desc),
              ])
              ..limit(1))
            .getSingleOrNull();
    return (intakesPerDay: 0.0, dose: last?.dosage ?? 1);
  }

  Future<DateTime?> calculateReachDate(
    Medication med, {
    double additionalStock = 0,
  }) async {
    final dailyReq = await getDailyRequirement(med.id);
    if (dailyReq <= 0) return null;

    final days = (med.stock + additionalStock) / dailyReq;
    if (days.isInfinite || days.isNaN) return null;

    return DateTime.now().add(Duration(days: days.floor()));
  }

  Future<double?> calculateDaysRemaining(Medication med) async {
    final dailyReq = await getDailyRequirement(med.id);
    if (dailyReq <= 0) return null;
    return med.stock / dailyReq;
  }

  Future<List<Medication>> getLowStockMedications() async {
    final meds = await db.getAllMedications();
    // Filter out items that already have a pending order
    final pendingItems = await db.watchAllPendingOrderItems().first;
    final pendingMedIds = pendingItems
        .map((o) => o.medicationId)
        .whereType<int>()
        .toSet();

    List<Medication> lowMeds = [];
    for (var med in meds) {
      if (med.minStock <= 0 || pendingMedIds.contains(med.id)) continue;
      final days = await calculateDaysRemaining(med);
      if (days != null && days <= med.minStock) {
        lowMeds.add(med);
      }
    }
    return lowMeds;
  }

  Future<List<Accessory>> getLowStockAccessories() async {
    final allAccs = await db.getAllAccessories();
    final allLinks = await db.getAllMedicationAccessories();
    final pendingItems = await db.watchAllPendingOrderItems().first;
    final pendingAccIds = pendingItems
        .map((o) => o.accessoryId)
        .whereType<int>()
        .toSet();

    List<Accessory> lowAccs = [];
    for (var a in allAccs) {
      if (pendingAccIds.contains(a.id)) continue;

      // If user set a specific minStock > 0, use it
      if (a.minStock > 0) {
        if (a.stock <= a.minStock) {
          lowAccs.add(a);
        }
        continue;
      }

      // Fallback to Dashboard logic:
      // check if this accessory has any link with consumption > 0
      final hasPositiveConsumption = allLinks
          .where((l) => l.accessoryId == a.id)
          .any((l) => l.defaultQuantity > 0);

      if (!hasPositiveConsumption) {
        if (a.stock <= 0) lowAccs.add(a);
      } else {
        if (a.stock < 5) lowAccs.add(a);
      }
    }
    return lowAccs;
  }

  Future<List<String>> getLowStockItemsSummary() async {
    final lowMeds = await getLowStockMedications();
    final lowAccs = await getLowStockAccessories();

    return [...lowMeds.map((m) => m.name), ...lowAccs.map((a) => a.name)];
  }
}
