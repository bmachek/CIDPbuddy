import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:fl_chart/fl_chart.dart';
import '../providers/diary_provider.dart';
import 'nerd_stats_page.dart';
import 'wearing_off_page.dart';
import '../../../core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';

class StatisticsPage extends StatefulWidget {
  const StatisticsPage({super.key});

  @override
  State<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends State<StatisticsPage> {
  late final Stream<(List<InfusionLogData>, List<Medication>)> _data =
      Rx.combineLatest2(
        Provider.of<DiaryProvider>(context, listen: false).infusionLogsStream,
        Provider.of<AppDatabase>(context, listen: false).watchAllMedications(),
        (logs, medications) => (logs, medications),
      );

  /// The medication the patient picked; null means "not picked yet".
  int? _selectedId;

  /// Doses only add up within one medication: units differ, and tablets taken
  /// daily would drown the infusions. Starts with the latest infusion.
  int _currentId(List<InfusionLogData> logs, Map<int, Medication> meds) {
    final ids = logs.map((l) => l.medicationId).toSet();
    if (ids.contains(_selectedId)) return _selectedId!;
    return ids
            .where((id) => meds[id]?.type == MedicationType.infusion)
            .firstOrNull ??
        ids.first;
  }

  Widget _buildMedicationPicker(
    BuildContext context,
    List<int> ids,
    Map<int, Medication> meds,
    int current,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 32),
      child: DropdownButtonFormField<int>(
        key: ValueKey(current),
        initialValue: current,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: context.l10n.medicationFallbackName,
          prefixIcon: const Icon(Icons.medication_rounded),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        ),
        items: [
          for (final id in ids)
            DropdownMenuItem(
              value: id,
              child: Text(
                meds[id]?.name ?? context.l10n.dashboardUnknownMedication,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: (id) => setState(() => _selectedId = id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(title: Text(context.l10n.statisticsTitle)),
          StreamBuilder<(List<InfusionLogData>, List<Medication>)>(
            stream: _data,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return SliverFillRemaining(
                  hasScrollBody: false,
                  child: _buildMessage(
                    context,
                    context.l10n.errorLoadingData,
                    Icons.error_outline_rounded,
                  ),
                );
              }
              if (!snapshot.hasData || snapshot.data!.$1.isEmpty) {
                return SliverFillRemaining(
                  hasScrollBody: false,
                  child: _buildMessage(
                    context,
                    context.l10n.statisticsEmpty,
                    Icons.bar_chart_rounded,
                  ),
                );
              }

              final (allLogs, medications) = snapshot.data!;
              final meds = {for (final m in medications) m.id: m};
              final ids = allLogs.map((l) => l.medicationId).toSet().toList();
              final current = _currentId(allLogs, meds);
              final logs = allLogs
                  .where((l) => l.medicationId == current)
                  .toList();
              final monthlyData = _processMonthlyData(context, logs);
              final axisFormat = NumberFormat.decimalPattern(context.localeTag);

              return SliverSafeArea(
                top: false,
                sliver: SliverPadding(
                  padding: const EdgeInsets.all(24.0),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      if (ids.any(
                        (id) => meds[id]?.type == MedicationType.infusion,
                      ))
                        _buildLinkCard(
                          context,
                          icon: Icons.radar_rounded,
                          title: context.l10n.wearingOffTitle,
                          subtitle: context.l10n.wearingOffCardSubtitle,
                          page: const WearingOffPage(),
                        ),
                      _buildLinkCard(
                        context,
                        icon: Icons.insights_rounded,
                        title: context.l10n.nerdTitle,
                        subtitle: context.l10n.nerdCardSubtitle,
                        page: const NerdStatsPage(),
                      ),
                      const SizedBox(height: 16),
                      if (ids.length > 1)
                        _buildMedicationPicker(context, ids, meds, current),
                      Text(
                        context.l10n.statisticsMonthlyDose,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: AppStatusColors.of(context).accentText,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.l10n.statisticsMonthlyDoseSubtitle,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 32),
                      SizedBox(
                        height: 260,
                        child: BarChart(
                          BarChartData(
                            alignment: BarChartAlignment.spaceAround,
                            maxY: _getMaxY(monthlyData),
                            barTouchData: BarTouchData(
                              enabled: true,
                              touchTooltipData: BarTouchTooltipData(
                                getTooltipColor: (_) => Theme.of(
                                  context,
                                ).colorScheme.secondaryContainer,
                                tooltipBorderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            titlesData: FlTitlesData(
                              show: true,
                              bottomTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  getTitlesWidget: (value, meta) {
                                    final index = value.toInt();
                                    if (index >= 0 &&
                                        index < monthlyData.length) {
                                      return SideTitleWidget(
                                        meta: meta,
                                        child: Text(
                                          monthlyData[index].month,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurface,
                                          ),
                                        ),
                                      );
                                    }
                                    return const SizedBox();
                                  },
                                  reservedSize: 40,
                                ),
                              ),
                              leftTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  reservedSize: 48,
                                  getTitlesWidget: (value, meta) => Text(
                                    axisFormat.format(value.toInt()),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                              topTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              rightTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                            ),
                            gridData: FlGridData(
                              show: true,
                              drawVerticalLine: false,
                              getDrawingHorizontalLine: (value) => FlLine(
                                color: Theme.of(
                                  context,
                                ).dividerColor.withValues(alpha: 0.1),
                                strokeWidth: 1,
                              ),
                            ),
                            borderData: FlBorderData(show: false),
                            barGroups: _buildBarGroups(context, monthlyData),
                          ),
                        ),
                      ),
                      const SizedBox(height: 48),
                      _buildSummary(context, logs, allLogs, meds[current]),
                    ]),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLinkCard(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget page,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(icon, color: AppStatusColors.of(context).accentText),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => page),
        ),
      ),
    );
  }

  Widget _buildMessage(BuildContext context, String text, IconData icon) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 40,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<_MonthDosage> _processMonthlyData(
    BuildContext context,
    List<InfusionLogData> logs,
  ) {
    final Map<String, double> grouped = {};
    // Sort logs by date first (ascending for chart)
    final sortedLogs = List<InfusionLogData>.from(logs)
      ..sort((a, b) => a.date.compareTo(b.date));

    for (var log in sortedLogs) {
      final key = AppDateFormat.monthAxis(context, log.date);
      grouped[key] = (grouped[key] ?? 0) + log.dosage;
    }

    // Convert map to list, take last 6 months
    final result = grouped.entries
        .map((e) => _MonthDosage(e.key, e.value))
        .toList();
    return result.length > 6 ? result.sublist(result.length - 6) : result;
  }

  double _getMaxY(List<_MonthDosage> data) {
    if (data.isEmpty) return 10;
    final max = data.map((e) => e.dosage).reduce((a, b) => a > b ? a : b);
    return max * 1.2; // Add some padding
  }

  List<BarChartGroupData> _buildBarGroups(
    BuildContext context,
    List<_MonthDosage> data,
  ) {
    return List.generate(data.length, (i) {
      return BarChartGroupData(
        x: i,
        barRods: [
          BarChartRodData(
            toY: data[i].dosage,
            color: Theme.of(context).colorScheme.primary,
            width: 24,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
            backDrawRodData: BackgroundBarChartRodData(
              show: true,
              toY: _getMaxY(data),
              color: Theme.of(
                context,
              ).colorScheme.primary.withValues(alpha: 0.05),
            ),
          ),
        ],
      );
    });
  }

  Widget _buildSummary(
    BuildContext context,
    List<InfusionLogData> logs,
    List<InfusionLogData> allLogs,
    Medication? medication,
  ) {
    final total = logs.fold<double>(0, (sum, item) => sum + item.dosage);
    final count = logs.length;
    final avg = count > 0 ? total / count : 0.0;
    final intFormat = NumberFormat.decimalPattern(context.localeTag);
    final oneDecimal = NumberFormat.decimalPatternDigits(
      locale: context.localeTag,
      decimalDigits: 1,
    );

    String dose(double value) => medication == null
        ? context.l10n.unitsValue(oneDecimal.format(value))
        : '${oneDecimal.format(value)} ${medication.unit}';

    // The weight belongs to the patient, not to one medication.
    double? lastWeight;
    for (final log in allLogs) {
      if (log.bodyWeight != null) {
        lastWeight = log.bodyWeight;
        break;
      }
    }

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.secondaryContainer.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: Theme.of(
            context,
          ).colorScheme.secondaryContainer.withValues(alpha: 0.1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.statisticsSummary,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 16),
          _buildSummaryRow(
            context,
            medication?.type == MedicationType.pill
                ? context.l10n.statisticsTotalIntakes
                : context.l10n.statisticsTotalInfusions,
            intFormat.format(count),
            Icons.history_rounded,
          ),
          _buildSummaryRow(
            context,
            context.l10n.statisticsTotalDose,
            dose(total),
            Icons.summarize_rounded,
          ),
          _buildSummaryRow(
            context,
            context.l10n.statisticsAverageDose,
            dose(avg),
            Icons.analytics_rounded,
          ),
          if (lastWeight != null)
            _buildSummaryRow(
              context,
              context.l10n.statisticsLastWeight,
              context.l10n.kilogramsValue(oneDecimal.format(lastWeight)),
              Icons.monitor_weight_rounded,
            ),
        ],
      ),
    );
  }

  Widget _buildSummaryRow(
    BuildContext context,
    String label,
    String value,
    IconData icon,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: AppStatusColors.of(context).accentText),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthDosage {
  final String month;
  final double dosage;
  _MonthDosage(this.month, this.dosage);
}
