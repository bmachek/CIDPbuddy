import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/features/diary/services/doctor_report.dart';
import 'package:cidpbuddy/features/diary/services/schedule_label.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/features/diary/services/wearing_off.dart';
import 'package:cidpbuddy/l10n/generated/app_localizations.dart';

/// Lays a [DoctorReport] out as an A4 document. Black on white with one
/// accent colour: it gets printed, faxed and scanned.
class DoctorReportPdf {
  DoctorReportPdf(
    this._report, {
    required AppLocalizations l10n,
    required String localeTag,
    String patient = '',
    bool includeNotes = false,
  }) : _l10n = l10n,
       _localeTag = localeTag,
       _patient = patient.trim(),
       _includeNotes = includeNotes,
       _number = NumberFormat.decimalPattern(localeTag),
       _oneDecimal = NumberFormat.decimalPatternDigits(
         locale: localeTag,
         decimalDigits: 1,
       );

  final DoctorReport _report;
  final AppLocalizations _l10n;
  final String _localeTag;
  final String _patient;
  final bool _includeNotes;
  final NumberFormat _number;
  final NumberFormat _oneDecimal;

  static const _accent = PdfColor.fromInt(0xFF0052CC);
  static const _muted = PdfColor.fromInt(0xFF555555);
  static const _line = PdfColor.fromInt(0xFFCCCCCC);
  static const _none = '–';

  Future<Uint8List> build() async {
    Future<pw.Font> font(String name) async =>
        pw.Font.ttf(await rootBundle.load('assets/google_fonts/$name.ttf'));

    final document = pw.Document(
      title: _l10n.reportTitle,
      theme: pw.ThemeData.withFont(
        base: await font('Outfit-Regular'),
        bold: await font('Outfit-Bold'),
      ).copyWith(defaultTextStyle: const pw.TextStyle(fontSize: 9)),
    );
    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        // Only a guard against endless layouts; a year of twice-weekly
        // infusions with notes stays far below it.
        maxPages: 200,
        footer: _footer,
        build: (_) => [
          ..._header(),
          ..._medications(),
          ..._symptoms(),
          ..._cycles(),
          ..._vitals(),
          ..._infusions(),
          if (_includeNotes) ..._notes(),
        ],
      ),
    );
    return document.save();
  }

  String _date(DateTime date) => AppDateFormat.dateIn(_localeTag, date);

  String _amount(double value, String unit) => '${_number.format(value)} $unit';

  List<pw.Widget> _header() => [
    pw.Text(
      _l10n.reportTitle,
      style: pw.TextStyle(
        fontSize: 20,
        fontWeight: pw.FontWeight.bold,
        color: _accent,
      ),
    ),
    pw.SizedBox(height: 4),
    if (_patient.isNotEmpty)
      pw.Text(
        _patient,
        style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
      ),
    pw.Text(
      '${_date(_report.from)} – ${_date(_report.to)}',
      style: const pw.TextStyle(fontSize: 11),
    ),
  ];

  // On every page: printed sheets get separated.
  pw.Widget _footer(pw.Context context) {
    const style = pw.TextStyle(fontSize: 7.5, color: _muted);
    return pw.Padding(
      padding: const pw.EdgeInsets.only(top: 12),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Expanded(
            child: pw.Text(
              [
                if (_patient.isNotEmpty) _patient,
                _l10n.reportCreatedOn(_date(_report.to)),
                _l10n.reportSource,
              ].join(' · '),
              style: style,
            ),
          ),
          pw.SizedBox(width: 12),
          pw.Text(
            _l10n.reportPage(context.pageNumber, context.pagesCount),
            style: style,
          ),
        ],
      ),
    );
  }

  /// A heading that never ends up alone at the bottom of a page.
  List<pw.Widget> _section(String title, {String? caption}) => [
    pw.NewPage(freeSpace: 90),
    pw.SizedBox(height: 18),
    pw.Text(
      title,
      style: pw.TextStyle(
        fontSize: 13,
        fontWeight: pw.FontWeight.bold,
        color: _accent,
      ),
    ),
    if (caption != null)
      pw.Text(caption, style: const pw.TextStyle(fontSize: 8, color: _muted)),
    pw.SizedBox(height: 6),
  ];

  pw.Widget _table(
    List<String> headers,
    List<List<String>> rows, {
    required Map<int, pw.TableColumnWidth> widths,
    Set<int> numeric = const {},
    double padding = 4,
  }) => pw.TableHelper.fromTextArray(
    headers: headers,
    data: rows,
    columnWidths: widths,
    border: const pw.TableBorder(
      horizontalInside: pw.BorderSide(color: _line, width: 0.5),
      bottom: pw.BorderSide(color: _line, width: 0.5),
    ),
    cellPadding: pw.EdgeInsets.symmetric(horizontal: padding, vertical: 3),
    headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
    cellStyle: const pw.TextStyle(fontSize: 8.5),
    headerAlignment: pw.Alignment.bottomLeft,
    headerAlignments: {
      for (final column in numeric) column: pw.Alignment.bottomRight,
    },
    cellAlignments: {
      for (final column in numeric) column: pw.Alignment.topRight,
    },
  );

  String _schedule(InfusionSchedule schedule, String unit) {
    final weekdays = scheduleWeekdays(_localeTag, schedule);
    final times = [
      for (final time in (schedule.intakeTimes ?? '').split(','))
        if (DateFormat.Hm().tryParse(time.trim()) case final parsed?)
          AppDateFormat.timeIn(_localeTag, parsed),
    ];
    return [
      weekdays.isEmpty ? scheduleFrequencyLabel(_l10n, schedule) : weekdays,
      _amount(schedule.dosage, unit),
      if (times.isNotEmpty) times.join(', '),
    ].join(' · ');
  }

  List<pw.Widget> _medications() {
    if (_report.medications.isEmpty) return const [];
    return [
      ..._section(_l10n.reportMedications),
      _table(
        [
          _l10n.medicationFallbackName,
          _l10n.reportSchedule,
          _l10n.reportDoses,
          _l10n.reportTotalDose,
        ],
        [
          for (final m in _report.medications)
            [
              [
                m.medication.name,
                if (m.medication.dosage.trim().isNotEmpty) m.medication.dosage,
              ].join('\n'),
              if (m.medication.discontinuedAt case final ended?)
                _l10n.reportDiscontinuedOn(_date(ended))
              else if (m.schedules.isEmpty)
                _none
              else
                [
                  for (final s in m.schedules) _schedule(s, m.medication.unit),
                ].join('\n'),
              _number.format(m.count),
              if (m.count == 0)
                _none
              else
                _amount(m.totalDose, m.medication.unit),
            ],
        ],
        widths: const {
          0: pw.FlexColumnWidth(5),
          1: pw.FlexColumnWidth(5),
          2: pw.FlexColumnWidth(1.6),
          3: pw.FlexColumnWidth(2.4),
        },
        numeric: {2, 3},
      ),
    ];
  }

  List<pw.Widget> _symptoms() {
    if (_report.symptoms.isEmpty) return const [];
    return [
      ..._section(
        _l10n.reportSymptoms,
        caption: _l10n.reportSymptomsCaption(_report.entryCount),
      ),
      _table(
        [
          '',
          _l10n.reportTenMeans,
          for (final month in _report.months)
            AppDateFormat.monthAxisIn(_localeTag, month),
        ],
        [
          for (final MapEntry(key: symptom, value: averages)
              in _report.symptoms.entries)
            [
              symptom.label(_l10n),
              _scale(symptom),
              for (final average in averages)
                average == null ? _none : _oneDecimal.format(average),
            ],
        ],
        widths: {
          0: const pw.FixedColumnWidth(84),
          1: const pw.FixedColumnWidth(66),
          for (var i = 0; i < _report.months.length; i++)
            i + 2: const pw.FlexColumnWidth(),
        },
        numeric: {for (var i = 0; i < _report.months.length; i++) i + 2},
        padding: 2,
      ),
    ];
  }

  String _scale(Symptom symptom) => switch (_report.scales[symptom]) {
    true => _l10n.wearingOffTenIsGood,
    false => _l10n.wearingOffTenIsBad,
    null => _l10n.reportScaleUnknown,
  };

  List<pw.Widget> _cycles() {
    final medication = _report.cycleMedication;
    if (medication == null || _report.cycles.isEmpty) return const [];
    final length = _report.cycles.values.first.cycleLength;
    final charted = _report.cycles.entries
        .where((e) => e.value.curve.length > 1 && length != null)
        .toList();
    return [
      ..._section(
        _l10n.reportCycles,
        caption: _l10n.reportCyclesCaption(WearingOffAnalysis.maxCycles),
      ),
      if (length != null)
        pw.Text(_l10n.reportInterval(medication.name, length.round())),
      for (final MapEntry(key: symptom, value: analysis)
          in _report.cycles.entries)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 3),
          child: pw.Text(_verdict(symptom.label(_l10n), analysis)),
        ),
      if (charted.isNotEmpty) ...[
        pw.SizedBox(height: 10),
        pw.Wrap(
          spacing: 20,
          runSpacing: 12,
          children: [
            for (final entry in charted) _chart(entry.key, entry.value),
          ],
        ),
      ],
    ];
  }

  String _verdict(String name, WearingOffAnalysis analysis) =>
      switch (analysis.verdict) {
        WearingOffVerdict.wearingOff => [
          _l10n.wearingOffPatternBody(
            name,
            analysis.worseCycles,
            analysis.comparedCycles,
            _oneDecimal.format(analysis.averageChange),
          ),
          if (analysis.onsetDay case final day?) _l10n.wearingOffOnset(day),
        ].join(' '),
        WearingOffVerdict.noPattern => _l10n.wearingOffNoPatternBody(
          name,
          analysis.comparedCycles,
        ),
        _ => _l10n.reportNoStatement(name),
      };

  pw.Widget _chart(Symptom symptom, WearingOffAnalysis analysis) {
    const axisText = pw.TextStyle(fontSize: 7, color: _muted);
    final lastDay = [
      ...analysis.points.map((p) => p.day),
      ...analysis.curve.map((p) => p.toDay),
    ].reduce(max);
    final step = max(1, (lastDay / 7).ceil());
    return pw.SizedBox(
      width: 245,
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            symptom.label(_l10n),
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 4),
          pw.SizedBox(
            height: 80,
            child: pw.Chart(
              grid: pw.CartesianGrid(
                xAxis: pw.FixedAxis<int>(
                  [for (var d = 0; d < lastDay + step; d += step) d],
                  textStyle: axisText,
                  format: _number.format,
                  color: _line,
                  marginStart: 6,
                  marginEnd: 6,
                ),
                yAxis: pw.FixedAxis<int>(
                  const [1, 4, 7, 10],
                  textStyle: axisText,
                  format: _number.format,
                  color: _line,
                  divisions: true,
                  divisionsColor: _line,
                ),
              ),
              datasets: [
                pw.PointDataSet(
                  color: PdfColor.fromInt(0xFF9DBDF0),
                  pointSize: 1.8,
                  data: [
                    for (final p in analysis.points)
                      pw.PointChartValue(p.day.toDouble(), p.score.toDouble()),
                  ],
                ),
                pw.LineDataSet(
                  color: _accent,
                  lineWidth: 1.4,
                  pointSize: 2.2,
                  data: [
                    for (final p in analysis.curve)
                      pw.PointChartValue((p.fromDay + p.toDay) / 2, p.average),
                  ],
                ),
              ],
            ),
          ),
          pw.Center(child: pw.Text(_l10n.wearingOffAxisDays, style: axisText)),
        ],
      ),
    );
  }

  List<pw.Widget> _vitals() {
    if (_report.vitals.isEmpty) return const [];
    return [
      ..._section(_l10n.reportVitals),
      _table(
        [
          '',
          _l10n.reportReadings,
          _l10n.reportAverage,
          _l10n.reportRange,
          _l10n.reportLatest,
        ],
        [
          for (final MapEntry(key: vital, value: v) in _report.vitals.entries)
            [
              switch (vital) {
                Vital.systolic => _l10n.fieldSystolic,
                Vital.diastolic => _l10n.fieldDiastolic,
                Vital.heartRate => _l10n.fieldHeartRate,
                Vital.temperature => _l10n.fieldTemperature,
                Vital.weight => _l10n.fieldWeight,
              },
              _number.format(v.count),
              _oneDecimal.format(v.average),
              '${_number.format(v.lowest)} – ${_number.format(v.highest)}',
              _number.format(v.latest),
            ],
        ],
        widths: const {
          0: pw.FlexColumnWidth(3),
          1: pw.FlexColumnWidth(2),
          2: pw.FlexColumnWidth(2),
          3: pw.FlexColumnWidth(3),
          4: pw.FlexColumnWidth(2),
        },
        numeric: {1, 2, 3, 4},
      ),
    ];
  }

  List<pw.Widget> _infusions() {
    if (_report.infusions.isEmpty) return const [];
    final medications = {
      for (final i in _report.infusions) i.medication.id: i.medication,
    };
    return [
      ..._section(_l10n.reportInfusions),
      for (final medication in medications.values) ...[
        pw.NewPage(freeSpace: 60),
        pw.Text(
          medication.name,
          style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 2),
        _table(
          [
            _l10n.fieldDate,
            _l10n.reportDose,
            _l10n.fieldWeight,
            _l10n.fieldBatchNumberShort,
          ],
          [
            for (final (:log, medication: own) in _report.infusions)
              if (own.id == medication.id)
                [
                  _date(log.date),
                  _amount(log.dosage, medication.unit),
                  if (log.bodyWeight case final weight?)
                    _number.format(weight)
                  else
                    _none,
                  if (log.batchNumber case final batch? when batch.isNotEmpty)
                    batch
                  else
                    _none,
                ],
          ],
          widths: const {
            0: pw.FlexColumnWidth(2),
            1: pw.FlexColumnWidth(2),
            2: pw.FlexColumnWidth(2),
            3: pw.FlexColumnWidth(4),
          },
          numeric: {1, 2},
          padding: 8,
        ),
        pw.SizedBox(height: 10),
      ],
    ];
  }

  /// Emoji are not in the font and would print as crossed-out boxes. Other
  /// missing characters keep their box: it shows that text was lost.
  static final _emoji = RegExp(
    r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}\u{200D}]',
    unicode: true,
  );

  List<pw.Widget> _notes() {
    if (_report.notes.isEmpty) return const [];
    return [
      ..._section(_l10n.fieldNotes),
      for (final note in _report.notes)
        pw.RichText(
          // A long note continues on the next page instead of failing.
          overflow: pw.TextOverflow.span,
          text: pw.TextSpan(
            style: const pw.TextStyle(fontSize: 9, lineSpacing: 1.5),
            children: [
              pw.TextSpan(
                text: '${_date(note.date)}  ',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              ),
              pw.TextSpan(text: '${note.text.replaceAll(_emoji, '').trim()}\n'),
            ],
          ),
        ),
    ];
  }
}
