import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import 'package:cidpbuddy/core/l10n/l10n_ext.dart';
import 'package:cidpbuddy/features/diary/services/nerd_stats.dart';
import 'package:cidpbuddy/features/diary/services/symptoms.dart';

/// A year of days as a grid of weeks, coloured by the score of one symptom.
///
/// The squares are too small to be the only way to a day, so the selected one
/// is described below the grid between two full-size buttons.
class YearHeatmap extends StatefulWidget {
  const YearHeatmap({super.key, required this.calendar, required this.symptom});

  final YearCalendar calendar;
  final Symptom symptom;

  /// One hue from "1" to "10". On the dark surface the high end is the light
  /// one, so that a high score stands out in both themes.
  static Color colorOf(double score, Brightness brightness) {
    final (low, high) = brightness == Brightness.dark
        ? (const Color(0xFF20345F), const Color(0xFFB5CFFF))
        : (const Color(0xFFCFE0FF), const Color(0xFF00338A));
    return Color.lerp(low, high, (score - 1) / 9)!;
  }

  @override
  State<YearHeatmap> createState() => _YearHeatmapState();
}

class _YearHeatmapState extends State<YearHeatmap> {
  /// One square including the gap to the next.
  static const double _pitch = 22;
  static const double _monthRow = 22;

  final _scroll = ScrollController();
  DateTime? _picked;

  YearCalendar get _calendar => widget.calendar;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _tap(Offset position) {
    final row = ((position.dy - _monthRow) / _pitch).floor();
    final index = (position.dx / _pitch).floor() * 7 + row;
    if (row < 0 || row > 6 || index < 0 || index >= _calendar.dayCount) return;
    setState(() => _picked = _calendar.dayAt(index));
  }

  void _step(int selected, int by) {
    final index = selected + by;
    setState(() => _picked = _calendar.dayAt(index));
    if (!_scroll.hasClients) return;
    // The list is reversed: offset 0 shows the current week at the right edge.
    final right = (_calendar.weekCount - 1 - index ~/ 7) * _pitch;
    final view = _scroll.position;
    if (right < view.pixels) {
      _scroll.jumpTo(right);
    } else if (right + _pitch > view.pixels + view.viewportDimension) {
      _scroll.jumpTo(right + _pitch - view.viewportDimension);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final locale = context.localeTag;
    final small = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final empty = scheme.onSurface.withValues(alpha: 0.08);
    final selected = _calendar
        .indexOf(_picked ?? _calendar.today)
        .clamp(0, _calendar.dayCount - 1);
    final day = _calendar.dayAt(selected);
    final score = _calendar.scores[day];
    final weekday = DateFormat.E(locale);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Every day is reachable, and read out, through the row below.
        ExcludeSemantics(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Fixed square size: larger text would no longer fit its row.
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: _monthRow),
                    for (var row = 0; row < 7; row++)
                      SizedBox(
                        height: _pitch,
                        child: row.isEven
                            ? Text(
                                weekday.format(_calendar.dayAt(row)),
                                style: small,
                              )
                            : null,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: GestureDetector(
                    onTapUp: (details) => _tap(details.localPosition),
                    child: CustomPaint(
                      size: Size(
                        _calendar.weekCount * _pitch,
                        _monthRow + 7 * _pitch,
                      ),
                      painter: _HeatmapPainter(
                        calendar: _calendar,
                        selected: selected,
                        brightness: theme.brightness,
                        empty: empty,
                        ink: scheme.onSurface,
                        labelStyle: DefaultTextStyle.of(
                          context,
                        ).style.merge(small),
                        locale: locale,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('1', style: small),
                const SizedBox(width: 4),
                for (var step = 1; step <= 10; step += 3)
                  Container(
                    width: 14,
                    height: 14,
                    margin: const EdgeInsets.only(right: 2),
                    color: YearHeatmap.colorOf(
                      step.toDouble(),
                      theme.brightness,
                    ),
                  ),
                const SizedBox(width: 2),
                Text('10', style: small),
              ],
            ),
            _legend(Container(color: empty), l10n.nerdNoRating, small),
            _legend(
              Center(
                child: CircleAvatar(
                  radius: 3,
                  backgroundColor: scheme.onSurface,
                ),
              ),
              l10n.nerdInfusionDay,
              small,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            IconButton(
              tooltip: l10n.nerdPreviousDay,
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: selected > 0 ? () => _step(selected, -1) : null,
            ),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Column(
                  children: [
                    Text(
                      DateFormat.yMMMEd(locale).format(day),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      [
                        score == null
                            ? l10n.nerdNoRating
                            : l10n.nerdScore(
                                widget.symptom.label(l10n),
                                (NumberFormat.decimalPattern(
                                  locale,
                                )..maximumFractionDigits = 1).format(score),
                              ),
                        if (_calendar.infusionDays.contains(day))
                          l10n.nerdInfusionDay,
                      ].join(' · '),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: l10n.nerdNextDay,
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: selected < _calendar.dayCount - 1
                  ? () => _step(selected, 1)
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _legend(Widget swatch, String label, TextStyle style) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox(width: 14, height: 14, child: swatch),
      const SizedBox(width: 4),
      Text(label, style: style),
    ],
  );
}

class _HeatmapPainter extends CustomPainter {
  const _HeatmapPainter({
    required this.calendar,
    required this.selected,
    required this.brightness,
    required this.empty,
    required this.ink,
    required this.labelStyle,
    required this.locale,
  });

  final YearCalendar calendar;
  final int selected;
  final Brightness brightness;
  final Color empty;
  final Color ink;
  final TextStyle labelStyle;
  final String locale;

  @override
  void paint(Canvas canvas, Size size) {
    const pitch = _YearHeatmapState._pitch;
    const top = _YearHeatmapState._monthRow;
    final month = DateFormat.MMM(locale);

    for (var index = 0; index < calendar.dayCount; index++) {
      final day = calendar.dayAt(index);
      final cell = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          index ~/ 7 * pitch + 1,
          top + index % 7 * pitch + 1,
          pitch - 2,
          pitch - 2,
        ),
        const Radius.circular(4),
      );
      final score = calendar.scores[day];
      final fill = score == null
          ? empty
          : YearHeatmap.colorOf(score, brightness);
      canvas.drawRRect(cell, Paint()..color = fill);

      if (calendar.infusionDays.contains(day)) {
        final dot = score == null
            ? ink
            : ThemeData.estimateBrightnessForColor(fill) == Brightness.dark
            ? Colors.white
            : Colors.black;
        canvas.drawCircle(cell.center, 3, Paint()..color = dot);
      }
      if (index == selected) {
        canvas.drawRRect(
          cell,
          Paint()
            ..color = ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      // Above the week that contains the first of the month; not in the last
      // column, where the name would be cut off.
      if (day.day == 1 && index ~/ 7 < calendar.weekCount - 1) {
        final label = TextPainter(
          text: TextSpan(text: month.format(day), style: labelStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        label.paint(canvas, Offset(index ~/ 7 * pitch + 1, 0));
        label.dispose();
      }
    }
  }

  @override
  bool shouldRepaint(_HeatmapPainter old) =>
      old.calendar != calendar ||
      old.selected != selected ||
      old.brightness != brightness ||
      old.locale != locale;
}
