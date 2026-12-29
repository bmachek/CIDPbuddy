import 'dart:math';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/features/diary/services/wearing_off.dart';

/// A medication as the report lists it.
typedef ReportMedication = ({
  Medication medication,
  List<InfusionSchedule> schedules,
  int count,
  double totalDose,
});

enum Vital { systolic, diastolic, heartRate, temperature, weight }

typedef VitalSummary = ({
  int count,
  double average,
  double lowest,
  double highest,
  double latest,
});

typedef ReportNote = ({DateTime date, String text});

/// Everything a doctor's appointment needs from the diary, for one period.
/// Only gathers and averages; `DoctorReportPdf` puts it on paper.
class DoctorReport {
  const DoctorReport._({
    required this.from,
    required this.to,
    required this.medications,
    required this.infusions,
    required this.doseCount,
    required this.entryCount,
    required this.months,
    required this.symptoms,
    required this.scales,
    required this.vitals,
    required this.notes,
    required this.cycleMedication,
    required this.cycles,
  });

  factory DoctorReport.build({
    required List<InfusionLogData> logs,
    required List<DiaryEntry> entries,
    required List<Medication> medications,
    required List<InfusionSchedule> schedules,
    required bool? Function(Symptom symptom) highIsGood,
    required int months,
    required DateTime now,
  }) {
    final from = DateTime(now.year, now.month - months, now.day);
    bool inPeriod(DateTime date) => !date.isBefore(from) && !date.isAfter(now);

    int byDate(DateTime a, DateTime b) => a.compareTo(b);
    final periodLogs = logs.where((l) => inPeriod(l.date)).toList()
      ..sort((a, b) => byDate(a.date, b.date));
    final periodEntries = entries.where((e) => inPeriod(e.date)).toList()
      ..sort((a, b) => byDate(a.date, b.date));
    final byId = {for (final m in medications) m.id: m};

    final listed = <ReportMedication>[];
    for (final medication in medications) {
      final own = periodLogs.where((l) => l.medicationId == medication.id);
      final ended = medication.discontinuedAt;
      if (ended != null && own.isEmpty && !inPeriod(ended)) continue;
      listed.add((
        medication: medication,
        schedules: [
          if (ended == null)
            for (final s in schedules)
              if (s.isActive && s.medicationId == medication.id) s,
        ],
        count: own.length,
        totalDose: own.fold(0, (sum, l) => sum + l.dosage),
      ));
    }

    final infusions = [
      for (final log in periodLogs)
        if (byId[log.medicationId] case final medication?
            when medication.type == MedicationType.infusion)
          (log: log, medication: medication),
    ];

    final monthStarts = [
      for (var i = months; i >= 0; i--) DateTime(now.year, now.month - i),
    ];
    final symptoms = <Symptom, List<double?>>{};
    for (final symptom in Symptom.values) {
      final averages = [
        for (final month in monthStarts)
          _average([
            for (final entry in periodEntries)
              if (entry.date.year == month.year &&
                  entry.date.month == month.month)
                ?symptom.scoreOf(entry),
          ]),
      ];
      if (averages.any((a) => a != null)) symptoms[symptom] = averages;
    }

    final cycleMedication = infusions.lastOrNull?.medication;
    return DoctorReport._(
      from: from,
      to: now,
      medications: listed,
      infusions: infusions,
      doseCount: periodLogs.length,
      entryCount: periodEntries.length,
      months: monthStarts,
      symptoms: symptoms,
      scales: {for (final s in symptoms.keys) s: highIsGood(s)},
      vitals: _vitals(periodLogs, periodEntries),
      notes:
          [
              for (final log in periodLogs)
                (date: log.date, text: log.notes ?? ''),
              for (final entry in periodEntries)
                (date: entry.date, text: entry.notes ?? ''),
            ].where((n) => n.text.trim().isNotEmpty).toList()
            ..sort((a, b) => byDate(a.date, b.date)),
      cycleMedication: cycleMedication,
      // The same numbers as on the wearing-off page, so the patient and the
      // doctor look at one result: recent cycles, not cut at the period.
      cycles: {
        if (cycleMedication != null)
          for (final symptom in symptoms.keys)
            symptom: WearingOffAnalysis.analyze(
              infusions: [
                for (final log in logs)
                  if (log.medicationId == cycleMedication.id) log.date,
              ],
              ratings: [
                for (final entry in entries)
                  if (symptom.scoreOf(entry) case final score?)
                    (date: entry.date, score: score),
              ],
              highIsGood: highIsGood(symptom),
              now: now,
            ),
      },
    );
  }

  final DateTime from;
  final DateTime to;
  final List<ReportMedication> medications;

  /// Infusions of the period, oldest first. Tablets are only counted.
  final List<({InfusionLogData log, Medication medication})> infusions;
  final int doseCount;
  final int entryCount;

  /// First days of the months the averages in [symptoms] belong to.
  final List<DateTime> months;

  /// Average rating per month, null for months without one. Symptoms never
  /// rated in the period are missing.
  final Map<Symptom, List<double?>> symptoms;

  /// Whether 10 is good (true) or bad (false); null if never specified.
  final Map<Symptom, bool?> scales;
  final Map<Vital, VitalSummary> vitals;
  final List<ReportNote> notes;

  /// The latest infusion medication, which [cycles] refers to.
  final Medication? cycleMedication;
  final Map<Symptom, WearingOffAnalysis> cycles;

  bool get isEmpty => doseCount == 0 && entryCount == 0;

  static double? _average(List<int> values) => values.isEmpty
      ? null
      : values.fold<int>(0, (sum, v) => sum + v) / values.length;

  static Map<Vital, VitalSummary> _vitals(
    List<InfusionLogData> logs,
    List<DiaryEntry> entries,
  ) {
    final weights = [
      for (final log in logs)
        if (log.bodyWeight case final weight?) (date: log.date, value: weight),
      for (final entry in entries)
        if (entry.weight case final weight?) (date: entry.date, value: weight),
    ]..sort((a, b) => a.date.compareTo(b.date));
    final values = <Vital, List<double>>{
      Vital.systolic: [for (final e in entries) ?e.systolicBP],
      Vital.diastolic: [for (final e in entries) ?e.diastolicBP],
      Vital.heartRate: [for (final e in entries) ?e.heartRate?.toDouble()],
      Vital.temperature: [for (final e in entries) ?e.temperature],
      Vital.weight: [for (final w in weights) w.value],
    };
    return {
      for (final MapEntry(key: vital, value: list) in values.entries)
        if (list.isNotEmpty)
          vital: (
            count: list.length,
            average: list.reduce((a, b) => a + b) / list.length,
            lowest: list.reduce(min),
            highest: list.reduce(max),
            latest: list.last,
          ),
    };
  }
}
