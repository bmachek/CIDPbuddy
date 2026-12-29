import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/features/inventory/services/travel_plan.dart';

typedef _Data = ({
  List<Medication> medications,
  List<InfusionSchedule> schedules,
  List<PlannedInfusion> planned,
  List<Accessory> accessories,
  List<MedicationAccessory> links,
});

/// Packing list for a trip, with the amounts worked out from the schedules.
class TravelPage extends StatefulWidget {
  const TravelPage({super.key, this.initialTrip});

  /// Shown instead of the stored trip.
  final Trip? initialTrip;

  @override
  State<TravelPage> createState() => _TravelPageState();
}

class _TravelPageState extends State<TravelPage> {
  late final Stream<_Data> _data = () {
    final db = Provider.of<AppDatabase>(context, listen: false);
    return Rx.combineLatest5(
      db.watchAllMedications(),
      db.watchSchedules(),
      db.watchPlannedInfusions(),
      db.watchAllAccessories(),
      db.watchAllMedicationAccessories(),
      (medications, schedules, planned, accessories, links) => (
        medications: medications,
        schedules: schedules,
        planned: planned,
        accessories: accessories,
        links: links,
      ),
    );
  }();

  SharedPreferences? _prefs;
  Trip? _trip;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _trip = widget.initialTrip ?? Trip.load(prefs);
    });
  }

  void _update(Trip trip) {
    setState(() => _trip = trip);
    trip.save(_prefs!);
  }

  Future<void> _pickDates() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final trip = _trip;
    // The picker rejects a range that starts before its first day, and a trip
    // that has begun does.
    final first = trip != null && trip.from.isBefore(today) ? trip.from : today;
    final range = await showDateRangePicker(
      context: context,
      firstDate: first,
      lastDate: DateTime(now.year + 2, now.month, now.day),
      initialDateRange: trip == null
          ? null
          : DateTimeRange(start: trip.from, end: trip.to),
    );
    if (range == null || !mounted) return;
    _update(
      trip?.copyWith(from: range.start, to: range.end) ??
          Trip(from: range.start, to: range.end),
    );
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(dialogContext.l10n.travelDelete),
        content: Text(dialogContext.l10n.travelDeleteBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            child: Text(dialogContext.l10n.actionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _trip = null);
    await Trip.delete(_prefs!);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(title: Text(l10n.travelTitle)),
          StreamBuilder<_Data>(
            stream: _data,
            builder: (context, snapshot) {
              final data = snapshot.data;
              if (snapshot.hasError || data == null || _prefs == null) {
                return SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: snapshot.hasError
                        ? Text(l10n.errorLoadingData)
                        : CircularProgressIndicator(
                            semanticsLabel: l10n.loading,
                          ),
                  ),
                );
              }
              return SliverSafeArea(
                top: false,
                sliver: SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverList.list(
                    children: _buildContent(context, data),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _buildContent(BuildContext context, _Data data) {
    final l10n = context.l10n;
    final trip = _trip;
    if (trip == null) {
      return [
        Text(l10n.travelIntro),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _pickDates,
          icon: const Icon(Icons.date_range_rounded),
          label: Text(l10n.travelPickDates),
        ),
        const SizedBox(height: 32),
        ..._buildZoneInfo(context),
      ];
    }

    final plan = TravelPlan.of(
      trip: trip,
      medications: data.medications,
      schedules: data.schedules,
      planned: data.planned,
      accessories: data.accessories,
      links: data.links,
      now: DateTime.now(),
    );
    final extras = {
      'certificate': l10n.travelCertificate,
      'report': l10n.travelReport,
      'cooling': l10n.travelCooling,
      'sharps': l10n.travelSharps,
      'contacts': l10n.travelContacts,
      'charger': l10n.travelCharger,
    };
    final keys = [
      for (final item in [...plan.medications, ...plan.supplies])
        if (item.doses > 0) item.key,
      for (final medication in plan.asNeeded) _asNeededKey(medication),
      ...extras.keys,
    ];

    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.date_range_rounded),
        title: Text(
          '${AppDateFormat.date(context, trip.from)} – '
          '${AppDateFormat.date(context, trip.to)}',
        ),
        subtitle: Text(l10n.travelDates),
        trailing: const Icon(Icons.edit_rounded),
        onTap: _pickDates,
      ),
      _buildReserve(context, trip),
      const SizedBox(height: 16),
      Text(
        l10n.travelPacked(
          quantityLabel(context, keys.where(trip.packed.contains).length),
          quantityLabel(context, keys.length),
        ),
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 8),
      ExcludeSemantics(
        child: LinearProgressIndicator(
          value: keys.where(trip.packed.contains).length / keys.length,
          minHeight: 8,
          borderRadius: BorderRadius.circular(4),
        ),
      ),
      const SizedBox(height: 24),
      if (plan.medications.isNotEmpty || plan.asNeeded.isNotEmpty)
        _heading(context, l10n.travelMedication),
      for (final item in plan.medications) _buildItem(context, trip, item),
      for (final medication in plan.asNeeded)
        _buildTick(
          trip,
          _asNeededKey(medication),
          medication.name,
          Text(l10n.travelAsNeeded),
        ),
      if (plan.supplies.isNotEmpty) ...[
        const SizedBox(height: 24),
        _heading(context, l10n.travelSupplies),
        for (final item in plan.supplies) _buildItem(context, trip, item),
      ],
      const SizedBox(height: 24),
      _heading(context, l10n.travelAlso),
      for (final MapEntry(:key, :value) in extras.entries)
        _buildTick(trip, key, value, null),
      const SizedBox(height: 16),
      _note(context, Icons.flight_rounded, l10n.travelHandLuggage),
      const SizedBox(height: 32),
      ..._buildZoneInfo(context),
      const SizedBox(height: 32),
      TextButton.icon(
        onPressed: _delete,
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.error,
        ),
        icon: const Icon(Icons.delete_outline_rounded),
        label: Text(l10n.travelDelete),
      ),
    ];
  }

  static String _asNeededKey(Medication medication) =>
      'as-needed-${medication.id}';

  Widget _buildReserve(BuildContext context, Trip trip) {
    final l10n = context.l10n;
    final days = trip.reserveDays;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.travelReserve(days),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              Text(l10n.travelReserveHint, style: _muted(context)),
            ],
          ),
        ),
        IconButton(
          tooltip: l10n.travelReserveLess,
          icon: const Icon(Icons.remove_circle_outline_rounded),
          onPressed: days > 0
              ? () => _update(trip.copyWith(reserveDays: days - 1))
              : null,
        ),
        IconButton(
          tooltip: l10n.travelReserveMore,
          icon: const Icon(Icons.add_circle_outline_rounded),
          onPressed: days < Trip.maxReserveDays
              ? () => _update(trip.copyWith(reserveDays: days + 1))
              : null,
        ),
      ],
    );
  }

  Widget _buildItem(BuildContext context, Trip trip, TravelItem item) {
    final l10n = context.l10n;
    String amount(double value) =>
        '${quantityLabel(context, value)} ${item.unit}';

    if (item.doses == 0) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(item.name),
        subtitle: Text(l10n.travelNoDose),
      );
    }
    final warning = AppStatusColors.of(context).warning;
    return _buildTick(
      trip,
      item.key,
      item.name,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.travelNeed(amount(item.needed), item.doses)),
          if (item.isShort)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: warning),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    l10n.travelShort(
                      amount(item.missing),
                      amount(item.leftAtDeparture),
                    ),
                    style: TextStyle(color: warning),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildTick(Trip trip, String key, String title, Widget? subtitle) =>
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: trip.packed.contains(key),
        // Not [trip]: a second tap can come before the next frame.
        onChanged: (ticked) {
          final packed = _trip!.packed;
          _update(
            _trip!.copyWith(
              packed: ticked! ? {...packed, key} : packed.difference({key}),
            ),
          );
        },
        title: Text(title),
        subtitle: subtitle,
      );

  List<Widget> _buildZoneInfo(BuildContext context) => [
    _heading(context, context.l10n.travelZoneTitle),
    const SizedBox(height: 8),
    _note(context, Icons.schedule_rounded, context.l10n.travelZoneBody),
  ];

  Widget _heading(BuildContext context, String text) => Text(
    text,
    style: Theme.of(context).textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.bold,
      color: AppStatusColors.of(context).accentText,
    ),
  );

  Widget _note(BuildContext context, IconData icon, String text) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 20, color: _muted(context).color),
      const SizedBox(width: 12),
      Expanded(child: Text(text, style: _muted(context))),
    ],
  );

  TextStyle _muted(BuildContext context) => TextStyle(
    color: Theme.of(context).colorScheme.onSurfaceVariant,
    fontSize: 13,
  );
}
