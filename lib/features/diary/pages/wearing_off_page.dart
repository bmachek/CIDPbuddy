import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/features/diary/providers/diary_provider.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/features/diary/services/wearing_off.dart';

typedef _Data = ({
  List<InfusionLogData> logs,
  List<Medication> medications,
  List<DiaryEntry> entries,
  SharedPreferences prefs,
});

/// Shows a symptom over the days since the last infusion, and whether it gets
/// worse before the next one. See [WearingOffAnalysis] for the reasoning.
class WearingOffPage extends StatefulWidget {
  const WearingOffPage({super.key});

  @override
  State<WearingOffPage> createState() => _WearingOffPageState();
}

class _WearingOffPageState extends State<WearingOffPage> {
  late final Stream<_Data> _data = () {
    final diary = Provider.of<DiaryProvider>(context, listen: false);
    final db = Provider.of<AppDatabase>(context, listen: false);
    return Rx.combineLatest4(
      diary.infusionLogsStream,
      db.watchAllMedications(),
      diary.diaryEntriesStream,
      Stream.fromFuture(SharedPreferences.getInstance()),
      (logs, medications, entries, prefs) => (
        logs: logs,
        medications: medications,
        entries: entries,
        prefs: prefs,
      ),
    );
  }();

  int? _medicationId;
  Symptom _symptom = Symptom.strength;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(title: Text(l10n.wearingOffTitle)),
          StreamBuilder<_Data>(
            stream: _data,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return _buildMessage(
                  context,
                  l10n.errorLoadingData,
                  Icons.error_outline_rounded,
                );
              }
              final data = snapshot.data;
              if (data == null) {
                return SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(
                      semanticsLabel: l10n.loading,
                    ),
                  ),
                );
              }
              // Newest first, like the logs: tablets have no cycle.
              final logged = data.logs.map((l) => l.medicationId).toSet();
              final byId = {for (final m in data.medications) m.id: m};
              final medications = [
                for (final id in logged)
                  if (byId[id]?.type == MedicationType.infusion) byId[id]!,
              ];
              if (medications.isEmpty) {
                return _buildMessage(
                  context,
                  l10n.wearingOffEmpty,
                  Icons.water_drop_outlined,
                );
              }
              return SliverSafeArea(
                top: false,
                sliver: SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverList.list(
                    children: _buildContent(context, data, medications),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _buildContent(
    BuildContext context,
    _Data data,
    List<Medication> medications,
  ) {
    final l10n = context.l10n;
    final muted = TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontSize: 13,
    );
    final medication = medications.firstWhere(
      (m) => m.id == _medicationId,
      orElse: () => medications.first,
    );
    final analysis = WearingOffAnalysis.analyze(
      infusions: [
        for (final log in data.logs)
          if (log.medicationId == medication.id) log.date,
      ],
      ratings: [
        for (final entry in data.entries)
          if (_symptom.scoreOf(entry) case final score?)
            (date: entry.date, score: score),
      ],
      highIsGood: _symptom.highIsGood(data.prefs),
      now: DateTime.now(),
    );
    final name = _symptom.label(l10n);
    final today = analysis.today;
    final length = analysis.cycleLength;

    return [
      if (medications.length > 1) ...[
        DropdownButtonFormField<int>(
          key: ValueKey(medication.id),
          initialValue: medication.id,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: l10n.medicationFallbackName,
            prefixIcon: const Icon(Icons.medication_rounded),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
          ),
          items: [
            for (final m in medications)
              DropdownMenuItem(
                value: m.id,
                child: Text(m.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (id) => setState(() => _medicationId = id),
        ),
        const SizedBox(height: 16),
      ],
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
      _buildVerdict(context, analysis, name),
      if (_symptom.isAmbiguous) ...[
        const SizedBox(height: 16),
        _buildDirection(context, data.prefs, name),
      ],
      const SizedBox(height: 32),
      Text(
        l10n.wearingOffChartTitle(name),
        style: Theme.of(context).textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.bold,
          color: AppStatusColors.of(context).accentText,
        ),
      ),
      if (today != null && length != null) ...[
        const SizedBox(height: 8),
        Text(l10n.wearingOffToday(today, length.round()), style: muted),
      ],
      const SizedBox(height: 24),
      if (analysis.points.isEmpty)
        Text(l10n.wearingOffNoRatings(name), style: muted)
      else ...[
        SizedBox(height: 260, child: _buildChart(context, analysis, name)),
        const SizedBox(height: 16),
        Text(
          l10n.wearingOffChartCaption(WearingOffAnalysis.maxCycles),
          style: muted,
        ),
        const SizedBox(height: 8),
        _buildTable(context, analysis),
      ],
      const SizedBox(height: 24),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: muted.color),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.wearingOffDisclaimer, style: muted)),
        ],
      ),
    ];
  }

  Widget _buildVerdict(
    BuildContext context,
    WearingOffAnalysis analysis,
    String name,
  ) {
    final l10n = context.l10n;
    final status = AppStatusColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final points = NumberFormat.decimalPatternDigits(
      locale: context.localeTag,
      decimalDigits: 1,
    ).format(analysis.averageChange);

    final (icon, color, title, body) = switch (analysis.verdict) {
      WearingOffVerdict.wearingOff => (
        Icons.trending_down_rounded,
        status.warning,
        l10n.wearingOffPatternTitle,
        [
          l10n.wearingOffPatternBody(
            name,
            analysis.worseCycles,
            analysis.comparedCycles,
            points,
          ),
          if (analysis.onsetDay case final day?) l10n.wearingOffOnset(day),
        ].join(' '),
      ),
      WearingOffVerdict.noPattern => (
        Icons.trending_flat_rounded,
        status.success,
        l10n.wearingOffNoPatternTitle,
        l10n.wearingOffNoPatternBody(name, analysis.comparedCycles),
      ),
      WearingOffVerdict.directionUnknown => (
        Icons.help_outline_rounded,
        status.accentText,
        l10n.wearingOffDirectionTitle,
        l10n.wearingOffDirectionBody,
      ),
      WearingOffVerdict.cycleTooShort => (
        Icons.hourglass_empty_rounded,
        status.inactive,
        l10n.wearingOffNoPatternTitle,
        l10n.wearingOffTooShort,
      ),
      WearingOffVerdict.notEnoughData => (
        Icons.hourglass_empty_rounded,
        status.inactive,
        l10n.wearingOffNotEnoughTitle,
        l10n.wearingOffNotEnoughBody(
          name,
          analysis.comparedCycles,
          WearingOffAnalysis.minCycles,
        ),
      ),
    };

    return MergeSemantics(
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: scheme.secondaryContainer.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(body),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDirection(
    BuildContext context,
    SharedPreferences prefs,
    String name,
  ) {
    final l10n = context.l10n;
    final current = _symptom.highIsGood(prefs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.wearingOffDirectionQuestion(name)),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            for (final (value, label) in [
              (true, l10n.wearingOffTenIsGood),
              (false, l10n.wearingOffTenIsBad),
            ])
              ChoiceChip(
                label: Text(label),
                selected: current == value,
                onSelected: (_) async {
                  await _symptom.setHighIsGood(prefs, value);
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
      ],
    );
  }

  String _dayLabel(BuildContext context, CurvePoint point) =>
      point.fromDay == point.toDay
      ? context.l10n.wearingOffDay(point.fromDay)
      : context.l10n.wearingOffDayRange(point.fromDay, point.toDay);

  Widget _buildChart(
    BuildContext context,
    WearingOffAnalysis analysis,
    String name,
  ) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final axis = NumberFormat.decimalPattern(context.localeTag);
    final average = NumberFormat.decimalPatternDigits(
      locale: context.localeTag,
      decimalDigits: 1,
    );
    final axisStyle = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final length = analysis.cycleLength;
    final lastDay = [
      ...analysis.points.map((p) => p.day),
      ...analysis.curve.map((p) => p.toDay),
      (length ?? 7).ceil(),
    ].reduce(max);
    final step = max(1, (lastDay / 7).ceil());

    // The values are in the table below; a screen reader gets those.
    return Semantics(
      label: l10n.wearingOffChartTitle(name),
      excludeSemantics: true,
      child: LineChart(
        LineChartData(
          minX: 0,
          maxX: lastDay.toDouble(),
          minY: 0,
          maxY: 11,
          rangeAnnotations: RangeAnnotations(
            verticalRangeAnnotations: [
              if (length != null && lastDay > length * 2 / 3)
                VerticalRangeAnnotation(
                  x1: length * 2 / 3,
                  x2: lastDay.toDouble(),
                  color: scheme.onSurface.withValues(alpha: 0.06),
                ),
            ],
          ),
          gridData: FlGridData(
            drawVerticalLine: false,
            horizontalInterval: 5,
            getDrawingHorizontalLine: (_) => FlLine(
              color: scheme.onSurface.withValues(alpha: 0.12),
              strokeWidth: 1,
            ),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                interval: 1,
                reservedSize: 32,
                getTitlesWidget: (value, meta) =>
                    value == 1 || value == 5 || value == 10
                    ? SideTitleWidget(
                        meta: meta,
                        child: Text(axis.format(value), style: axisStyle),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            bottomTitles: AxisTitles(
              axisNameWidget: Text(l10n.wearingOffAxisDays, style: axisStyle),
              axisNameSize: 24,
              sideTitles: SideTitles(
                showTitles: true,
                interval: 1,
                reservedSize: 28,
                getTitlesWidget: (value, meta) => value.round() % step == 0
                    ? SideTitleWidget(
                        meta: meta,
                        child: Text(axis.format(value), style: axisStyle),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              fitInsideHorizontally: true,
              fitInsideVertically: true,
              getTooltipColor: (_) => scheme.secondaryContainer,
              getTooltipItems: (spots) => [
                for (final spot in spots)
                  spot.barIndex == 0
                      ? null
                      : LineTooltipItem(
                          '${_dayLabel(context, analysis.curve[spot.spotIndex])}'
                          '\n${average.format(spot.y)}',
                          TextStyle(
                            color: scheme.onSecondaryContainer,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
              ],
            ),
          ),
          lineBarsData: [
            // The single ratings: dots without a line.
            LineChartBarData(
              spots: [
                for (final p
                    in analysis.points.toList()
                      ..sort((a, b) => a.day.compareTo(b.day)))
                  FlSpot(p.day.toDouble(), p.score.toDouble()),
              ],
              barWidth: 0,
              color: Colors.transparent,
              dotData: FlDotData(
                getDotPainter: (_, _, _, _) => FlDotCirclePainter(
                  radius: 4,
                  color: scheme.primary.withValues(alpha: 0.3),
                  strokeWidth: 0,
                ),
              ),
            ),
            LineChartBarData(
              spots: [
                for (final p in analysis.curve)
                  FlSpot((p.fromDay + p.toDay) / 2, p.average),
              ],
              barWidth: 2,
              color: scheme.primary,
              isStrokeCapRound: true,
              isStrokeJoinRound: true,
              dotData: FlDotData(
                getDotPainter: (_, _, _, _) => FlDotCirclePainter(
                  radius: 4,
                  color: scheme.primary,
                  strokeWidth: 2,
                  strokeColor: scheme.surface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTable(BuildContext context, WearingOffAnalysis analysis) {
    final average = NumberFormat.decimalPatternDigits(
      locale: context.localeTag,
      decimalDigits: 1,
    );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      shape: const Border(),
      title: Text(context.l10n.wearingOffShowValues),
      children: [
        for (final point in analysis.curve)
          MergeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(child: Text(_dayLabel(context, point))),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      context.l10n.wearingOffTableValue(
                        point.entries,
                        average.format(point.average),
                      ),
                      textAlign: TextAlign.end,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildMessage(BuildContext context, String text, IconData icon) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 40, color: color),
            const SizedBox(height: 16),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: color),
            ),
          ],
        ),
      ),
    );
  }
}
