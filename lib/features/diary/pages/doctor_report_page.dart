import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:share_plus/share_plus.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/core/theme/app_colors.dart';
import 'package:cidpbuddy/features/diary/providers/diary_provider.dart';
import 'package:cidpbuddy/features/diary/services/doctor_report.dart';
import 'package:cidpbuddy/features/diary/services/doctor_report_pdf.dart';

typedef _Data = ({
  List<InfusionLogData> logs,
  List<DiaryEntry> entries,
  List<Medication> medications,
  List<InfusionSchedule> schedules,
});

/// Turns the diary into a PDF for the next appointment. It is made on the
/// device and goes only where the patient sends it.
class DoctorReportPage extends StatefulWidget {
  const DoctorReportPage({super.key});

  @override
  State<DoctorReportPage> createState() => _DoctorReportPageState();
}

class _DoctorReportPageState extends State<DoctorReportPage> {
  late final Stream<_Data> _data = () {
    final db = Provider.of<AppDatabase>(context, listen: false);
    return Rx.combineLatest4(
      db.watchInfusionLogs(),
      db.watchDiaryEntries(),
      db.watchAllMedications(),
      db.watchSchedules(),
      (logs, entries, medications, schedules) => (
        logs: logs,
        entries: entries,
        medications: medications,
        schedules: schedules,
      ),
    );
  }();

  final _patientController = TextEditingController();
  final _shareKey = GlobalKey();
  int _months = 6;

  // Off by default: notes can hold things that were never meant for others.
  bool _includeNotes = false;
  bool _isWorking = false;

  @override
  void dispose() {
    _patientController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(title: Text(l10n.reportTitle)),
          StreamBuilder<_Data>(
            stream: _data,
            builder: (context, snapshot) {
              final data = snapshot.data;
              if (snapshot.hasError || data == null) {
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
              final report = DoctorReport.build(
                logs: data.logs,
                entries: data.entries,
                medications: data.medications,
                schedules: data.schedules,
                highIsGood: Provider.of<DiaryProvider>(context).highIsGood,
                months: _months,
                now: DateTime.now(),
              );
              return SliverSafeArea(
                top: false,
                sliver: SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverList.list(
                    children: _buildContent(context, report),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _buildContent(BuildContext context, DoctorReport report) {
    final l10n = context.l10n;
    final muted = TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final number = NumberFormat.decimalPattern(context.localeTag);
    final canCreate = !report.isEmpty && !_isWorking;

    return [
      Text(l10n.reportIntro),
      const SizedBox(height: 24),
      Text(
        l10n.sectionPeriod,
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        children: [
          for (final months in const [3, 6, 12])
            ChoiceChip(
              label: Text(l10n.reportLastMonths(months)),
              selected: months == _months,
              onSelected: (_) => setState(() => _months = months),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        report.isEmpty
            ? l10n.reportEmpty
            : l10n.reportContents(
                number.format(report.doseCount),
                number.format(report.entryCount),
              ),
        style: muted,
      ),
      const SizedBox(height: 24),
      TextField(
        controller: _patientController,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(
          labelText: l10n.reportPatient,
          helperText: l10n.reportPatientHint,
          helperMaxLines: 3,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
      const SizedBox(height: 8),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.reportIncludeNotes),
        subtitle: Text(l10n.reportIncludeNotesHint),
        value: _includeNotes,
        onChanged: (value) => setState(() => _includeNotes = value),
      ),
      const SizedBox(height: 24),
      FilledButton.icon(
        key: _shareKey,
        onPressed: canCreate ? () => _run(report, _share) : null,
        icon: _isWorking
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.share_rounded),
        label: Text(l10n.reportShare),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: canCreate ? () => _run(report, _save) : null,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppStatusColors.of(context).accentText,
        ),
        icon: const Icon(Icons.download_rounded),
        label: Text(l10n.reportSave),
      ),
      const SizedBox(height: 24),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline_rounded, size: 18, color: muted.color),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.reportPrivacy, style: muted)),
        ],
      ),
    ];
  }

  /// Creates the PDF and hands it to [deliver].
  Future<void> _run(
    DoctorReport report,
    Future<void> Function(Uint8List bytes, String fileName) deliver,
  ) async {
    final pdf = DoctorReportPdf(
      report,
      l10n: context.l10n,
      localeTag: context.localeTag,
      patient: _patientController.text,
      includeNotes: _includeNotes,
    );
    final day = report.to.toIso8601String().substring(0, 10);
    setState(() => _isWorking = true);
    try {
      await deliver(await pdf.build(), 'cidpbuddy_report_$day.pdf');
    } catch (e, stack) {
      debugPrint('Creating the report failed: $e\n$stack');
      if (mounted) _showMessage(context.l10n.reportFailed);
    } finally {
      if (mounted) setState(() => _isWorking = false);
    }
  }

  Future<void> _share(Uint8List bytes, String fileName) async {
    // iPads anchor the share sheet to a rectangle and fail without one.
    final box = _shareKey.currentContext?.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(bytes, mimeType: 'application/pdf', name: fileName),
        ],
        fileNameOverrides: [fileName],
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  Future<void> _save(Uint8List bytes, String fileName) async {
    final saved = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: 'application/pdf',
    );
    if (saved != null && mounted) _showMessage(context.l10n.reportSaved);
  }

  void _showMessage(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}
