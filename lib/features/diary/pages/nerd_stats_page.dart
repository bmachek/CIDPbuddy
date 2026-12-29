import 'dart:math';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/features/diary/providers/diary_provider.dart';
import 'package:cidpbuddy/features/diary/services/nerd_stats.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/features/diary/widgets/year_heatmap.dart';

typedef _Data = ({
  List<InfusionLogData> logs,
  List<DiaryEntry> entries,
  List<Medication> medications,
  List<InfusionSchedule> schedules,
  List<PendingOrderItem> openOrderItems,
});

/// Lifetime totals, a heatmap of the past year and how long the stock lasts.
class NerdStatsPage extends StatefulWidget {
  const NerdStatsPage({super.key});

  @override
  State<NerdStatsPage> createState() => _NerdStatsPageState();
}

class _NerdStatsPageState extends State<NerdStatsPage> {
  late final Stream<_Data> _data = () {
    final diary = Provider.of<DiaryProvider>(context, listen: false);
    final db = Provider.of<AppDatabase>(context, listen: false);
    return Rx.combineLatest5(
      diary.infusionLogsStream,
      diary.diaryEntriesStream,
      db.watchAllMedications(),
      db.watchSchedules(),
      db.watchAllPendingOrderItems(),
      (logs, entries, medications, schedules, openOrderItems) => (
        logs: logs,
        entries: entries,
        medications: medications,
        schedules: schedules,
        openOrderItems: openOrderItems,
      ),
    );
  }();

  Symptom _symptom = Symptom.strength;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(title: Text(l10n.nerdTitle)),
          StreamBuilder<_Data>(
            stream: _data,
            builder: (context, snapshot) {
              final data = snapshot.data;
              if (data == null || snapshot.hasError) {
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
                    children: [
                      ..._buildLifetime(context, data),
                      const SizedBox(height: 40),
                      ..._buildYear(context, data),
                      const SizedBox(height: 40),
                      ..._buildForecast(context, data),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _heading(BuildContext context, String title, String subtitle) =>
      [
        Text(
          title,
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.bold,
            color: AppStatusColors.of(context).accentText,
          ),
        ),
        const SizedBox(height: 4),
        Text(subtitle, style: _muted(context)),
        const SizedBox(height: 16),
      ];

  TextStyle _muted(BuildContext context) => TextStyle(
    color: Theme.of(context).colorScheme.onSurfaceVariant,
    fontSize: 13,
  );

  List<Widget> _buildLifetime(BuildContext context, _Data data) {
    final l10n = context.l10n;
    final stats = LifetimeStats.of(
      logs: data.logs,
      entries: data.entries,
      medications: data.medications,
    );
    final tiles = [
      (quantityLabel(context, stats.infusions), l10n.nerdInfusions),
      (quantityLabel(context, stats.batches), l10n.nerdBatches),
      (quantityLabel(context, stats.entries), l10n.nerdEntries),
      (quantityLabel(context, stats.longestStreak), l10n.nerdStreak),
      if (stats.usualInterval case final days?)
        (quantityLabel(context, days), l10n.nerdInterval),
      if (stats.commonWeekday case final weekday?)
        (
          // 1 January 2024 was a Monday.
          DateFormat.EEEE(context.localeTag).format(DateTime(2024, 1, weekday)),
          l10n.nerdWeekday,
        ),
    ];
    return [
      ..._heading(
        context,
        l10n.nerdLifetime,
        stats.since == null
            ? l10n.statisticsEmpty
            : l10n.nerdSince(AppDateFormat.date(context, stats.since!)),
      ),
      for (var i = 0; i < tiles.length; i += 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildTile(context, tiles[i])),
                const SizedBox(width: 12),
                Expanded(
                  child: i + 1 < tiles.length
                      ? _buildTile(context, tiles[i + 1])
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      for (final total in stats.totals)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(total.medication.name),
          subtitle: Text(
            l10n.nerdDoseTotal(
              '${quantityLabel(context, total.dose)} ${total.medication.unit}',
              quantityLabel(context, total.count),
            ),
          ),
        ),
    ];
  }

  Widget _buildTile(BuildContext context, (String, String) tile) {
    final (value, label) = tile;
    return MergeSemantics(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.secondaryContainer.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(label, style: _muted(context)),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildYear(BuildContext context, _Data data) {
    final l10n = context.l10n;
    // Material counts from Sunday = 0, DateTime from Monday = 1 to Sunday = 7.
    final first = MaterialLocalizations.of(context).firstDayOfWeekIndex;
    return [
      ..._heading(context, l10n.nerdHeatmap, l10n.nerdHeatmapHint),
      Wrap(
        spacing: 8,
        children: [
          for (final symptom in Symptom.values)
            ChoiceChip(
              label: Text(symptom.label(l10n)),
              selected: symptom == _symptom,
              onSelected: (_) => setState(() => _symptom = symptom),
            ),
        ],
      ),
      const SizedBox(height: 16),
      YearHeatmap(
        symptom: _symptom,
        calendar: YearCalendar.of(
          logs: data.logs,
          entries: data.entries,
          medications: data.medications,
          symptom: _symptom,
          firstWeekday: first == 0 ? DateTime.sunday : first,
          now: DateTime.now(),
        ),
      ),
    ];
  }

  List<Widget> _buildForecast(BuildContext context, _Data data) {
    final l10n = context.l10n;
    final forecasts = StockForecast.of(
      medications: data.medications,
      schedules: data.schedules,
      openOrderItems: data.openOrderItems,
    );
    if (forecasts.isEmpty) {
      return _heading(context, l10n.nerdForecast, l10n.nerdForecastEmpty);
    }
    final longest = forecasts.map((f) => f.daysWithOrders).reduce(max);
    return [
      ..._heading(context, l10n.nerdForecast, l10n.nerdForecastHint),
      for (final forecast in forecasts)
        _buildForecastRow(context, forecast, max(1, longest)),
    ];
  }

  Widget _buildForecastRow(
    BuildContext context,
    StockForecast forecast,
    int longest,
  ) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final status = AppStatusColors.of(context);
    final color = forecast.isLow ? status.warning : status.accentText;
    final now = DateTime.now();
    String until(int days) => AppDateFormat.date(
      context,
      DateTime(now.year, now.month, now.day + days),
    );

    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              forecast.medication.name,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                height: 12,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: scheme.onSurface.withValues(alpha: 0.08)),
                    for (final (days, fill) in [
                      (forecast.daysWithOrders, color.withValues(alpha: 0.35)),
                      (forecast.days, color),
                    ])
                      FractionallySizedBox(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: days / longest,
                        child: ColoredBox(color: fill),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (forecast.isLow) ...[
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: status.warning,
                    semanticLabel: l10n.inventoryLowStock,
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Text(
                    forecast.medication.stock <= 0
                        ? l10n.nerdOutOfStock
                        : '${l10n.nerdDaysLeft(forecast.days)} · '
                              '${l10n.inventoryLastsUntil(until(forecast.days))}',
                  ),
                ),
              ],
            ),
            if (forecast.daysWithOrders > forecast.days)
              Text(
                l10n.nerdWithOrders(until(forecast.daysWithOrders)),
                style: _muted(context),
              ),
          ],
        ),
      ),
    );
  }
}
