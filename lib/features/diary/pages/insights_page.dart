import 'package:flutter/material.dart';

import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/features/diary/pages/doctor_report_page.dart';
import 'package:cidpbuddy/features/diary/pages/nerd_stats_page.dart';
import 'package:cidpbuddy/features/diary/pages/recall_search_page.dart';
import 'package:cidpbuddy/features/diary/pages/statistics_page.dart';
import 'package:cidpbuddy/features/diary/pages/wearing_off_page.dart';

/// Leads to everything that is worked out from the diary.
class InsightsPage extends StatelessWidget {
  const InsightsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(title: Text(l10n.insightsTitle)),
          SliverSafeArea(
            top: false,
            sliver: SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList.list(
                children: [
                  _buildCard(
                    context,
                    icon: Icons.summarize_rounded,
                    title: l10n.reportTitle,
                    subtitle: l10n.insightsReport,
                    page: const DoctorReportPage(),
                  ),
                  _buildCard(
                    context,
                    icon: Icons.radar_rounded,
                    title: l10n.wearingOffTitle,
                    subtitle: l10n.wearingOffCardSubtitle,
                    page: const WearingOffPage(),
                  ),
                  _buildCard(
                    context,
                    icon: Icons.bar_chart_rounded,
                    title: l10n.statisticsTitle,
                    subtitle: l10n.insightsStatistics,
                    page: const StatisticsPage(),
                  ),
                  _buildCard(
                    context,
                    icon: Icons.manage_search_rounded,
                    title: l10n.recallTitle,
                    subtitle: l10n.insightsRecall,
                    page: const RecallSearchPage(),
                  ),
                  _buildCard(
                    context,
                    icon: Icons.insights_rounded,
                    title: l10n.nerdTitle,
                    subtitle: l10n.nerdCardSubtitle,
                    page: const NerdStatsPage(),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget page,
  }) => Card(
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
