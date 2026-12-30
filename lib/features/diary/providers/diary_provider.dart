import 'package:flutter/material.dart';
import '../../../core/database/database.dart';
import 'package:drift/drift.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/symptoms.dart';

class DiaryProvider extends ChangeNotifier {
  final AppDatabase _db;

  DiaryProvider(this._db) {
    _loadScales();
  }

  final Map<Symptom, bool> _highIsGood = {};
  bool _disposed = false;

  /// Whether a high score of [symptom] is a good one; null while the patient
  /// has not said. See [Symptom.isAmbiguous].
  bool? highIsGood(Symptom symptom) =>
      symptom.isAmbiguous ? _highIsGood[symptom] : false;

  Future<void> setHighIsGood(Symptom symptom, bool value) async {
    _highIsGood[symptom] = value;
    notifyListeners();
    await symptom.setHighIsGood(await SharedPreferences.getInstance(), value);
  }

  Future<void> _loadScales() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    for (final symptom in Symptom.values) {
      final value = symptom.highIsGood(prefs);
      // An answer given while this was loading is the newer one.
      if (value != null) _highIsGood.putIfAbsent(symptom, () => value);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Stream<List<InfusionLogData>> get infusionLogsStream =>
      _db.watchInfusionLogs();
  Stream<List<DiaryEntry>> get diaryEntriesStream => _db.watchDiaryEntries();

  Stream<List<dynamic>> get combinedEntriesStream {
    return Rx.combineLatest4<
      List<InfusionLogData>,
      List<DiaryEntry>,
      List<PendingOrder>,
      List<Medication>,
      List<dynamic>
    >(
      _db.watchInfusionLogs(),
      _db.watchDiaryEntries(),
      _db.watchConfirmedOrders(),
      _db.watchAllMedications(),
      (logs, entries, orders, meds) {
        final List<dynamic> combined = [...logs, ...entries, ...orders];

        // Add mediation status events
        for (var med in meds) {
          combined.add(
            MedicationEvent(med, med.createdAt, MedicationEventType.created),
          );
          if (med.discontinuedAt != null) {
            combined.add(
              MedicationEvent(
                med,
                med.discontinuedAt!,
                MedicationEventType.discontinued,
              ),
            );
          }
        }

        combined.sort((a, b) {
          final aDate = _getDate(a);
          final bDate = _getDate(b);
          return bDate.compareTo(aDate);
        });
        return combined;
      },
    );
  }

  DateTime _getDate(dynamic entry) {
    if (entry is InfusionLogData) return entry.date;
    if (entry is DiaryEntry) return entry.date;
    // A delivered order without a delivery date used to fall back to
    // DateTime.now(). That is always the newest possible timestamp, and it was
    // recomputed on every stream emission, so such an order sat pinned at the
    // very top of the diary permanently. The delivery date is optional in the
    // wizard ("Gleich nach Bestätigung"), so fall back to when it was actually
    // confirmed; only rows predating that column have no date and sort last.
    if (entry is PendingOrder) {
      return entry.deliveryDate ??
          entry.confirmedAt ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }
    if (entry is MedicationEvent) return entry.date;
    return DateTime.now();
  }

  /// Records an infusion and deducts the stock. [plannedInfusionId] is the
  /// planned intake it fulfils; both are saved together, so that it cannot stay
  /// due after it has been logged.
  Future<void> logInfusion({
    required int medicationId,
    required double dosage,
    String? batchNumber,
    String? notes,
    double? bodyWeight,
    DateTime? date,
    String? photoPath,
    int? plannedInfusionId,
  }) async {
    // 1. Transaction to ensure database integrity
    await _db.transaction(() async {
      // 2. Reduce medication stock
      final med = await (_db.select(
        _db.medications,
      )..where((t) => t.id.equals(medicationId))).getSingle();
      await _db.updateMedication(med.copyWith(stock: med.stock - dosage));

      // 3. Find and reduce accessory stock (BOM logic)
      final accessories = await _db.getAccessoriesForMedication(medicationId);
      for (final link in accessories) {
        final acc = await (_db.select(
          _db.accessories,
        )..where((t) => t.id.equals(link.accessoryId))).getSingleOrNull();
        // A link whose supply was deleted must not lose the whole infusion.
        if (acc == null) continue;
        await _db.updateAccessory(
          acc.copyWith(stock: acc.stock - link.defaultQuantity),
        );
      }

      // 4. Create log entry
      await _db.insertInfusionLog(
        InfusionLogCompanion.insert(
          date: date ?? DateTime.now(),
          medicationId: medicationId,
          dosage: dosage,
          batchNumber: Value(batchNumber),
          notes: Value(notes),
          bodyWeight: Value(bodyWeight),
          photoPath: Value(photoPath),
        ),
      );
      if (plannedInfusionId != null) {
        await _db.completePlannedInfusion(plannedInfusionId);
      }
    });

    notifyListeners();
  }
}

enum MedicationEventType { created, discontinued }

class MedicationEvent {
  final Medication medication;
  final DateTime date;
  final MedicationEventType type;

  MedicationEvent(this.medication, this.date, this.type);
}
