import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:drift/drift.dart' as drift;
import '../../../core/database/database.dart';
import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/features/diary/providers/diary_provider.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';
import 'package:cidpbuddy/core/widgets/section_heading.dart';
import 'package:cidpbuddy/core/widgets/picker_field.dart';

class AddDiaryEntryPage extends StatefulWidget {
  final DiaryEntry? initialEntry;
  const AddDiaryEntryPage({super.key, this.initialEntry});

  @override
  State<AddDiaryEntryPage> createState() => _AddDiaryEntryPageState();
}

class _AddDiaryEntryPageState extends State<AddDiaryEntryPage> {
  final _formKey = GlobalKey<FormState>();
  DateTime _selectedDate = DateTime.now();
  final _systolicController = TextEditingController();
  final _diastolicController = TextEditingController();
  final _heartRateController = TextEditingController();
  final _tempController = TextEditingController();
  final _weightController = TextEditingController();
  final _notesController = TextEditingController();

  // Null until the patient rates the symptom: a score nobody gave must not end
  // up in the record.
  double? _strength;
  double? _sensory;
  double? _fatigue;
  double? _pain;
  double? _balance;
  bool _isSaving = false;

  /// Snapshot of the form as it was opened, so leaving the page can warn
  /// about unsaved edits — and only about real ones.
  late final DateTime _initialDate;
  late final List<String> _initialTexts;
  late final List<double?> _initialScores;

  List<TextEditingController> get _controllers => [
    _systolicController,
    _diastolicController,
    _heartRateController,
    _tempController,
    _weightController,
    _notesController,
  ];

  List<double?> get _scores => [_strength, _sensory, _fatigue, _pain, _balance];

  bool get _isDirty {
    if (_selectedDate != _initialDate) return true;
    for (var i = 0; i < _controllers.length; i++) {
      if (_controllers[i].text != _initialTexts[i]) return true;
    }
    for (var i = 0; i < _scores.length; i++) {
      if (_scores[i] != _initialScores[i]) return true;
    }
    return false;
  }

  /// Text-field representation of a stored number: `72` rather than `72.0`.
  static String _numberText(num? value) {
    if (value == null) return '';
    if (value is int || value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }

  /// Accepts both decimal separators; the keyboard depends on the locale.
  static double? _parseNumber(String text) =>
      double.tryParse(text.trim().replaceAll(',', '.'));

  @override
  void initState() {
    super.initState();
    if (widget.initialEntry != null) {
      final e = widget.initialEntry!;
      _selectedDate = e.date;
      _systolicController.text = _numberText(e.systolicBP);
      _diastolicController.text = _numberText(e.diastolicBP);
      _heartRateController.text = _numberText(e.heartRate);
      _tempController.text = _numberText(e.temperature);
      _weightController.text = _numberText(e.weight);
      _notesController.text = e.notes ?? '';
      _strength = e.strengthScore?.toDouble();
      _sensory = e.sensoryScore?.toDouble();
      _fatigue = e.fatigueScore?.toDouble();
      _pain = e.painScore?.toDouble();
      _balance = e.balanceScore?.toDouble();
    }
    _initialDate = _selectedDate;
    _initialTexts = _controllers.map((c) => c.text).toList();
    _initialScores = List.of(_scores);
    // PopScope.canPop is read in build, so typing must trigger a rebuild.
    for (final c in _controllers) {
      c.addListener(_onFieldChanged);
    }
  }

  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.discardChangesTitle),
        content: Text(context.l10n.discardChangesBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.actionKeepEditing),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(context.l10n.actionDiscard),
          ),
        ],
      ),
    );
    return discard ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final db = Provider.of<AppDatabase>(context);

    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final discard = await _confirmDiscard();
        if (discard && context.mounted) Navigator.pop(context);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.initialEntry == null
                ? context.l10n.diaryEntryTitleNew
                : context.l10n.diaryEntryTitleEdit,
          ),
        ),
        body: SafeArea(
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SectionHeading(context.l10n.sectionDateTime),
                  const SizedBox(height: 12),
                  PickerField(
                    value: AppDateFormat.dateTime(context, _selectedDate),
                    icon: Icons.calendar_today_rounded,
                    onTap: _pickDateTime,
                  ),
                  const SizedBox(height: 32),
                  SectionHeading(context.l10n.sectionVitals),
                  const SizedBox(height: 16),
                  Text(
                    context.l10n.bloodPressureCaption,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _buildNumberField(
                          _systolicController,
                          context.l10n.fieldSystolicShort,
                          Icons.favorite_border_rounded,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildNumberField(
                          _diastolicController,
                          context.l10n.fieldDiastolicShort,
                          Icons.favorite_border_rounded,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _buildNumberField(
                          _heartRateController,
                          context.l10n.fieldHeartRate,
                          Icons.monitor_heart_rounded,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildNumberField(
                          _tempController,
                          context.l10n.fieldTemperature,
                          Icons.thermostat_rounded,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildNumberField(
                    _weightController,
                    context.l10n.fieldWeight,
                    Icons.monitor_weight_rounded,
                  ),
                  const SizedBox(height: 32),
                  SectionHeading(context.l10n.sectionSymptoms),
                  const SizedBox(height: 8),
                  _buildSymptomRating(
                    Symptom.strength,
                    _strength,
                    (val) => setState(() => _strength = val),
                  ),
                  _buildSymptomRating(
                    Symptom.sensory,
                    _sensory,
                    (val) => setState(() => _sensory = val),
                  ),
                  _buildSymptomRating(
                    Symptom.fatigue,
                    _fatigue,
                    (val) => setState(() => _fatigue = val),
                  ),
                  _buildSymptomRating(
                    Symptom.pain,
                    _pain,
                    (val) => setState(() => _pain = val),
                  ),
                  _buildSymptomRating(
                    Symptom.balance,
                    _balance,
                    (val) => setState(() => _balance = val),
                  ),
                  const SizedBox(height: 32),
                  SectionHeading(context.l10n.sectionNotes),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesController,
                    decoration: InputDecoration(
                      hintText: context.l10n.diaryNotesHint,
                    ),
                    maxLines: 4,
                  ),
                  const SizedBox(height: 48),
                  ElevatedButton(
                    onPressed: _isSaving ? null : () => _saveEntry(db),
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                    child: Text(
                      context.l10n.diaryEntrySave,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickDateTime() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now(),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_selectedDate),
    );
    if (time == null || !mounted) return;
    setState(() {
      _selectedDate = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  /// An optional vital sign. Empty is fine; anything else must be a number
  /// above zero, otherwise the value would be dropped silently on save.
  String? _validateOptionalNumber(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    final value = _parseNumber(text);
    if (value == null) return context.l10n.validationEnterNumber;
    if (value <= 0) return context.l10n.validationPositiveNumber;
    return null;
  }

  Widget _buildNumberField(
    TextEditingController controller,
    String label,
    IconData icon,
  ) {
    return TextFormField(
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(
          icon,
          size: 20,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      validator: _validateOptionalNumber,
      autovalidateMode: AutovalidateMode.onUserInteraction,
    );
  }

  /// Ten buttons rather than a slider: nothing looks chosen before the first
  /// tap, and a button is easier to hit with a tremor than a slider stop.
  Widget _buildSymptomRating(
    Symptom symptom,
    double? value,
    ValueChanged<double?> onChanged,
  ) {
    final label = symptom.label(context.l10n);
    final highIsGood = context.watch<DiaryProvider>().highIsGood(symptom);
    final score = value?.round();
    final numberFormat = NumberFormat.decimalPattern(context.localeTag);
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: ConstrainedBox(
            // The height of the clear button, so rating a symptom does not
            // make everything below it jump.
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Expanded(
                  child: MergeSemantics(
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        if (score == null)
                          Expanded(
                            child: Text(
                              l10n.symptomNotRated,
                              textAlign: TextAlign.end,
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          )
                        else
                          Text(
                            numberFormat.format(score),
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (score != null)
                  IconButton(
                    tooltip: l10n.symptomClearRating(label),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => onChanged(null),
                  ),
              ],
            ),
          ),
        ),
        if (highIsGood != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              symptom.scaleLegend(l10n, highIsGood: highIsGood),
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
        for (final first in [1, 6]) ...[
          Row(
            children: [
              for (var i = first; i < first + 5; i++) ...[
                if (i > first) const SizedBox(width: 8),
                Expanded(
                  child: _buildScoreButton(
                    label: l10n.symptomScoreLabel(label, i),
                    text: numberFormat.format(i),
                    selected: i == score,
                    onTap: () {
                      onChanged(i.toDouble());
                      if (highIsGood == null) _askDirection(symptom);
                    },
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  /// Strength, sensation and balance can be rated either way round. Asked at
  /// the first rating, so that the legend is there from then on. Skipping
  /// keeps the score; the next rating asks again.
  Future<void> _askDirection(Symptom symptom) async {
    final diary = context.read<DiaryProvider>();
    final l10n = context.l10n;
    final (best, worst) = symptom.scaleEnds(l10n);
    final ten = NumberFormat.decimalPattern(context.localeTag).format(10);
    final highIsGood = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.wearingOffDirectionQuestion(symptom.label(l10n))),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.symptomScaleQuestionBody),
            const SizedBox(height: 16),
            for (final (value, meaning) in [(true, best), (false, worst)]) ...[
              OutlinedButton(
                onPressed: () => Navigator.pop(context, value),
                child: Text(
                  l10n.symptomScalePoint(ten, meaning),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.actionSkip),
          ),
        ],
      ),
    );
    if (highIsGood != null) await diary.setHighIsGood(symptom, highIsGood);
  }

  Widget _buildScoreButton({
    required String label,
    required String text,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: label,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? scheme.primary : scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Center(
              child: Text(
                text,
                style: TextStyle(
                  color: selected ? scheme.onPrimary : scheme.onSurface,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _saveEntry(AppDatabase db) async {
    if (_isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _isSaving = true);

    final heartRate = _parseNumber(_heartRateController.text);
    final entry = DiaryEntriesCompanion.insert(
      date: _selectedDate,
      systolicBP: drift.Value(_parseNumber(_systolicController.text)),
      diastolicBP: drift.Value(_parseNumber(_diastolicController.text)),
      heartRate: drift.Value(heartRate?.round()),
      temperature: drift.Value(_parseNumber(_tempController.text)),
      weight: drift.Value(_parseNumber(_weightController.text)),
      notes: drift.Value(_notesController.text),
      strengthScore: drift.Value(_strength?.round()),
      sensoryScore: drift.Value(_sensory?.round()),
      fatigueScore: drift.Value(_fatigue?.round()),
      painScore: drift.Value(_pain?.round()),
      balanceScore: drift.Value(_balance?.round()),
    );

    // Captured before the page closes: the confirmation must land on the
    // screen the patient returns to.
    final messenger = ScaffoldMessenger.of(context);
    final l10n = context.l10n;
    try {
      if (widget.initialEntry != null) {
        await db.updateDiaryEntry(
          widget.initialEntry!.copyWith(
            date: _selectedDate,
            systolicBP: entry.systolicBP,
            diastolicBP: entry.diastolicBP,
            heartRate: entry.heartRate,
            temperature: entry.temperature,
            weight: entry.weight,
            notes: entry.notes,
            strengthScore: entry.strengthScore,
            sensoryScore: entry.sensoryScore,
            fatigueScore: entry.fatigueScore,
            painScore: entry.painScore,
            balanceScore: entry.balanceScore,
          ),
        );
      } else {
        await db.insertDiaryEntry(entry);
      }
    } catch (e) {
      // Re-enable the button so the patient can retry instead of losing
      // the entry.
      if (!mounted) return;
      setState(() => _isSaving = false);
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveFailed('$e'))));
      return;
    }

    if (!mounted) return;
    Navigator.pop(context);
    messenger.showSnackBar(SnackBar(content: Text(l10n.savedDiaryEntry)));
  }
}
