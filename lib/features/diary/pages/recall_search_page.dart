import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/features/diary/providers/diary_provider.dart';
import 'package:cidpbuddy/features/diary/services/batch_search.dart';

typedef _Data = ({List<InfusionLogData> logs, List<Medication> medications});

/// Answers "did I have this recalled batch, and when?".
class RecallSearchPage extends StatefulWidget {
  const RecallSearchPage({super.key});

  @override
  State<RecallSearchPage> createState() => _RecallSearchPageState();
}

class _RecallSearchPageState extends State<RecallSearchPage> {
  late final Stream<_Data> _data = Rx.combineLatest2(
    Provider.of<DiaryProvider>(context, listen: false).infusionLogsStream,
    Provider.of<AppDatabase>(context, listen: false).watchAllMedications(),
    (logs, medications) => (logs: logs, medications: medications),
  );

  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverAppBar.large(title: Text(l10n.recallTitle)),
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
                      Text(l10n.recallIntro),
                      const SizedBox(height: 16),
                      _buildField(context),
                      const SizedBox(height: 24),
                      ValueListenableBuilder(
                        valueListenable: _input,
                        builder: (context, input, _) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: _buildResults(context, data, input.text),
                        ),
                      ),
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

  Widget _buildField(BuildContext context) {
    final l10n = context.l10n;
    return ValueListenableBuilder(
      valueListenable: _input,
      builder: (context, input, _) => TextField(
        controller: _input,
        autocorrect: false,
        enableSuggestions: false,
        textCapitalization: TextCapitalization.characters,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          labelText: l10n.fieldBatchNumberShort,
          helperText: l10n.recallFieldHint,
          helperMaxLines: 3,
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: input.text.isEmpty
              ? null
              : IconButton(
                  tooltip: l10n.recallClear,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: _input.clear,
                ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
    );
  }

  List<Widget> _buildResults(BuildContext context, _Data data, String input) {
    final l10n = context.l10n;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final names = {for (final m in data.medications) m.id: m};
    final queries = BatchSearch.queries(input);
    final missing = BatchSearch.withoutBatch(data.logs, data.medications);

    return [
      for (final query in queries) ...[
        _buildResult(context, BatchSearch.find(query, data.logs), names),
        const SizedBox(height: 16),
      ],
      if (missing.isNotEmpty)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          shape: const Border(),
          leading: Icon(
            Icons.help_outline_rounded,
            color: AppStatusColors.of(context).warning,
          ),
          title: Text(l10n.recallMissing(missing.length)),
          subtitle: Text(l10n.recallMissingHint),
          children: [for (final log in missing) _buildLog(context, log, names)],
        ),
      const SizedBox(height: 8),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.recallAdvice,
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ),
        ],
      ),
      if (queries.isEmpty) ..._buildAll(context, data, names),
    ];
  }

  Widget _buildResult(
    BuildContext context,
    BatchResult result,
    Map<int, Medication> names,
  ) {
    final l10n = context.l10n;
    final status = AppStatusColors.of(context);
    final (:query, :exact, :similar) = result;
    final tooShort =
        BatchSearch.normalize(query).length < BatchSearch.minLength;

    final (icon, color, title) = tooShort
        ? (
            Icons.more_horiz_rounded,
            status.inactive,
            l10n.recallTooShort(BatchSearch.minLength),
          )
        : exact.isNotEmpty
        ? (Icons.warning_amber_rounded, status.warning, l10n.recallFound(query))
        : similar.isNotEmpty
        ? (Icons.compare_rounded, status.warning, l10n.recallSimilar(query))
        : (
            Icons.search_off_rounded,
            status.inactive,
            l10n.recallNotFound(query),
          );

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.secondaryContainer.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (final log in exact) _buildLog(context, log, names),
          if (!tooShort && exact.isEmpty) ...[
            const SizedBox(height: 8),
            Text(l10n.recallNotFoundHint),
          ],
          if (similar.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(l10n.recallCompare),
            for (final log in similar) _buildLog(context, log, names),
          ],
        ],
      ),
    );
  }

  /// One dose: when, what and how much, and the batch as it was entered.
  Widget _buildLog(
    BuildContext context,
    InfusionLogData log,
    Map<int, Medication> names,
  ) {
    final medication = names[log.medicationId];
    final batch = log.batchNumber?.trim() ?? '';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(AppDateFormat.dateTime(context, log.date)),
      subtitle: Text(
        [
          medication?.name ?? context.l10n.dashboardUnknownMedication,
          '${quantityLabel(context, log.dosage)} ${medication?.unit ?? ''}'
              .trim(),
          if (batch.isNotEmpty) context.l10n.batchValue(batch),
        ].join('\n'),
      ),
    );
  }

  List<Widget> _buildAll(
    BuildContext context,
    _Data data,
    Map<int, Medication> names,
  ) {
    final l10n = context.l10n;
    final batches = BatchSearch.recorded(data.logs);
    return [
      const SizedBox(height: 32),
      Text(
        l10n.recallAll,
        style: Theme.of(context).textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.bold,
          color: AppStatusColors.of(context).accentText,
        ),
      ),
      const SizedBox(height: 8),
      if (batches.isEmpty) Text(l10n.recallEmpty),
      for (final (:batch, :logs) in batches)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(batch),
          subtitle: Text(
            [
              for (final id in {for (final log in logs) log.medicationId})
                names[id]?.name ?? l10n.dashboardUnknownMedication,
              {
                for (final log in logs.reversed)
                  AppDateFormat.date(context, log.date),
              }.join(' · '),
            ].join('\n'),
          ),
        ),
    ];
  }
}
