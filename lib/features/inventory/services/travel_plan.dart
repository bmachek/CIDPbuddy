import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/services/scheduler_service.dart';

/// A planned trip and what is already in the suitcase. Dates are calendar
/// days; the day of the return still counts as travelling.
class Trip {
  Trip({
    required this.from,
    required this.to,
    this.reserveDays = 3,
    this.packed = const {},
  });

  static const int maxReserveDays = 14;
  static const String _key = 'travel_trip';

  final DateTime from;
  final DateTime to;
  final int reserveDays;

  /// Keys of the ticked items, see [TravelItem.key].
  final Set<String> packed;

  Trip copyWith({
    DateTime? from,
    DateTime? to,
    int? reserveDays,
    Set<String>? packed,
  }) => Trip(
    from: from ?? this.from,
    to: to ?? this.to,
    reserveDays: reserveDays ?? this.reserveDays,
    packed: packed ?? this.packed,
  );

  static Trip? load(SharedPreferences prefs) {
    final stored = prefs.getString(_key);
    if (stored == null) return null;
    try {
      final json = jsonDecode(stored) as Map<String, dynamic>;
      return Trip(
        from: DateTime.parse(json['from'] as String),
        to: DateTime.parse(json['to'] as String),
        reserveDays: json['reserve'] as int,
        packed: {...(json['packed'] as List).cast<String>()},
      );
    } catch (_) {
      // Unreadable: better no trip than a page that never opens again.
      return null;
    }
  }

  Future<void> save(SharedPreferences prefs) => prefs.setString(
    _key,
    jsonEncode({
      // Without the time, so that the days stay the same in any time zone.
      'from': _day(from),
      'to': _day(to),
      'reserve': reserveDays,
      'packed': packed.toList(),
    }),
  );

  static Future<void> delete(SharedPreferences prefs) => prefs.remove(_key);

  static String _day(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}

/// Something to take along, with the amount the schedules call for.
class TravelItem {
  const TravelItem({
    required this.id,
    required this.name,
    required this.unit,
    required this.doses,
    required this.needed,
    required this.leftAtDeparture,
  });

  final String id;
  final String name;
  final String unit;
  final int doses;
  final double needed;

  /// Stock minus what is used until then, without open orders.
  final double leftAtDeparture;

  double get missing => max(0, needed - leftAtDeparture);
  bool get isShort => missing > 1e-6;

  /// Contains the amount: once more is needed, the tick has to go.
  String get key => '$id:${needed.toStringAsFixed(3)}';
}

/// What a [Trip] takes, calculated from the schedules.
class TravelPlan {
  const TravelPlan._(this.medications, this.supplies, this.asNeeded);

  factory TravelPlan.of({
    required Trip trip,
    required List<Medication> medications,
    required List<InfusionSchedule> schedules,
    required List<PlannedInfusion> planned,
    required List<Accessory> accessories,
    required List<MedicationAccessory> links,
    required DateTime now,
  }) {
    final from = DateTime(trip.from.year, trip.from.month, trip.from.day);
    final end = DateTime(
      trip.to.year,
      trip.to.month,
      trip.to.day + trip.reserveDays + 1,
    );
    final today = DateTime(now.year, now.month, now.day);

    final items = <TravelItem>[];
    final asNeeded = <Medication>[];
    final supplies = <int, ({int doses, double needed, double before})>{};

    for (final medication in medications) {
      if (medication.discontinuedAt != null) continue;
      final own = schedules.where(
        (s) => s.medicationId == medication.id && s.isActive,
      );
      // Appointments made by hand belong to no schedule.
      final byHand = planned.where(
        (p) =>
            p.medicationId == medication.id &&
            p.scheduleId == null &&
            !p.isCompleted,
      );
      final doses = [
        for (final schedule in own)
          for (final date in SchedulerService.datesFor(schedule, today, end))
            (date: date, amount: schedule.dosage),
        for (final appointment in byHand)
          if (!appointment.date.isBefore(today) &&
              appointment.date.isBefore(end))
            (date: appointment.date, amount: appointment.dosage),
      ];
      if (own.isEmpty && doses.isEmpty) {
        asNeeded.add(medication);
        continue;
      }

      final during = doses.where((d) => !d.date.isBefore(from)).toList();
      final before = doses
          .where((d) => d.date.isBefore(from) && d.date.isAfter(now))
          .toList();
      double sum(List<({DateTime date, double amount})> list) =>
          list.fold(0, (total, dose) => total + dose.amount);

      items.add(
        TravelItem(
          id: 'medication-${medication.id}',
          name: medication.name,
          unit: medication.unit,
          doses: during.length,
          needed: sum(during),
          leftAtDeparture: max(0, medication.stock - sum(before)),
        ),
      );
      // Each dose uses up the linked supplies once, whatever its size.
      for (final link in links.where((l) => l.medicationId == medication.id)) {
        final other = supplies[link.accessoryId];
        supplies[link.accessoryId] = (
          doses: during.length + (other?.doses ?? 0),
          needed: during.length * link.defaultQuantity + (other?.needed ?? 0),
          before: before.length * link.defaultQuantity + (other?.before ?? 0),
        );
      }
    }

    return TravelPlan._(items, [
      for (final accessory in accessories)
        if (supplies[accessory.id] case final use? when use.needed > 0)
          TravelItem(
            id: 'supply-${accessory.id}',
            name: accessory.name,
            unit: accessory.unit,
            doses: use.doses,
            needed: use.needed,
            leftAtDeparture: max(0, accessory.stock - use.before),
          ),
    ], asNeeded);
  }

  /// Every medication in use that has a schedule or appointment, also those
  /// that are not due during the trip.
  final List<TravelItem> medications;
  final List<TravelItem> supplies;

  /// Medications without any schedule.
  final List<Medication> asNeeded;
}
