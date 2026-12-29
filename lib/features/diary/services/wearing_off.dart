import 'dart:math';

/// One rating of one symptom.
typedef Rating = ({DateTime date, int score});

/// A rating placed in its infusion cycle.
typedef CyclePoint = ({int cycle, int day, int score});

/// The average rating of the days [fromDay] to [toDay] after an infusion.
typedef CurvePoint = ({int fromDay, int toDay, double average, int entries});

enum WearingOffVerdict {
  /// Too few cycles with ratings both early and late.
  notEnoughData,

  /// Infusions so close together that there is no "end of the cycle".
  cycleTooShort,

  /// It is not known whether a high score is good or bad.
  directionUnknown,

  /// Worse towards the end of the cycle, and not just once.
  wearingOff,

  noPattern,
}

/// Lines up the ratings of a symptom by the days since the last infusion, to
/// show whether the effect fades before the next one.
///
/// Every cycle is compared only with itself (its last third against the days
/// before). A patient who slowly recovers over a year would otherwise look
/// like one whose treatment wears off, or the other way round.
class WearingOffAnalysis {
  const WearingOffAnalysis._({
    required this.verdict,
    required this.cycleLength,
    required this.points,
    required this.curve,
    required this.comparedCycles,
    required this.worseCycles,
    required this.averageChange,
    required this.onsetDay,
    required this.today,
  });

  /// Older cycles often belong to another dose or interval.
  static const int maxCycles = 12;

  /// How many cycles must be comparable before anything is concluded.
  static const int minCycles = 3;

  /// Smaller average changes are within how differently one rates the same day.
  static const double minChange = 1;

  static const double _minWorseShare = 0.75;
  static const double _minCycleLength = 3;

  final WearingOffVerdict verdict;

  /// The usual number of days between infusions; null before the second one.
  final double? cycleLength;

  final List<CyclePoint> points;
  final List<CurvePoint> curve;

  /// Cycles with ratings both in the last third and before it.
  final int comparedCycles;
  final int worseCycles;

  /// How many points worse the last third is on average (negative: better).
  final double averageChange;

  /// The first day from which the average stays worse until the end.
  final int? onsetDay;

  /// Days since the last infusion; null once the next one is long overdue.
  final int? today;

  static bool isLate(int day, double cycleLength) => day * 3 > cycleLength * 2;

  static WearingOffAnalysis analyze({
    required Iterable<DateTime> infusions,
    required Iterable<Rating> ratings,
    required bool? highIsGood,
    required DateTime now,
  }) {
    final allCourses = _courses(infusions.where((d) => !d.isAfter(now)));
    final courses = allCourses.sublist(max(0, allCourses.length - maxCycles));
    final gaps = [
      for (var i = 1; i < courses.length; i++)
        _days(courses[i - 1].last, courses[i].first),
    ]..sort();
    final length = gaps.isEmpty ? null : _median(gaps);
    // A pause of months would stretch the picture; half a cycle of delay is
    // still informative.
    final lastDay = length == null ? 42 : (length * 1.5).ceil();

    final points = <CyclePoint>[];
    for (final rating in ratings) {
      final cycle = courses.lastIndexWhere(
        (c) => !c.first.isAfter(rating.date),
      );
      if (cycle < 0) continue;
      // Between the infusions of one course the treatment is still going on.
      if (rating.date.isBefore(courses[cycle].last)) continue;
      final day = _days(courses[cycle].last, rating.date);
      if (day <= lastDay) {
        points.add((cycle: cycle, day: day, score: rating.score));
      }
    }

    final sinceLast = courses.isEmpty ? null : _days(courses.last.last, now);
    final curve = _curve(points, length);

    WearingOffAnalysis result(
      WearingOffVerdict verdict, {
      int compared = 0,
      int worse = 0,
      double change = 0,
      int? onset,
    }) => WearingOffAnalysis._(
      verdict: verdict,
      cycleLength: length,
      points: points,
      curve: curve,
      comparedCycles: compared,
      worseCycles: worse,
      averageChange: change,
      onsetDay: onset,
      today: sinceLast != null && sinceLast <= lastDay ? sinceLast : null,
    );

    if (length == null) return result(WearingOffVerdict.notEnoughData);
    if (length < _minCycleLength) {
      return result(WearingOffVerdict.cycleTooShort);
    }

    final sign = (highIsGood ?? false) ? -1 : 1;
    final changes = <double>[];
    for (var cycle = 0; cycle < courses.length; cycle++) {
      final own = points.where((p) => p.cycle == cycle);
      final late = own.where((p) => isLate(p.day, length));
      final early = own.where((p) => !isLate(p.day, length));
      if (late.isEmpty || early.isEmpty) continue;
      changes.add(sign * (_average(late) - _average(early)));
    }
    if (changes.length < minCycles) {
      return result(WearingOffVerdict.notEnoughData, compared: changes.length);
    }
    if (highIsGood == null) {
      return result(
        WearingOffVerdict.directionUnknown,
        compared: changes.length,
      );
    }

    final worse = changes.where((c) => c > 0).length;
    final change = changes.reduce((a, b) => a + b) / changes.length;
    final wearsOff =
        change >= minChange && worse >= changes.length * _minWorseShare;
    return result(
      wearsOff ? WearingOffVerdict.wearingOff : WearingOffVerdict.noPattern,
      compared: changes.length,
      worse: worse,
      change: change,
      onset: wearsOff ? _onset(curve, points, length, sign) : null,
    );
  }

  /// Infusions on consecutive days are one course (two to five days in a row
  /// are common for intravenous treatment); the cycle runs between courses.
  static List<({DateTime first, DateTime last})> _courses(
    Iterable<DateTime> infusions,
  ) {
    final courses = <({DateTime first, DateTime last})>[];
    for (final date in infusions.toList()..sort()) {
      if (courses.isNotEmpty && _days(courses.last.last, date) <= 1) {
        courses.last = (first: courses.last.first, last: date);
      } else {
        courses.add((first: date, last: date));
      }
    }
    return courses;
  }

  /// Averages the ratings per day, or per group of days in long cycles, where
  /// single days have too few of them.
  static List<CurvePoint> _curve(List<CyclePoint> points, double? length) {
    final size = max(1, ((length ?? 0) / 10).ceil());
    final groups = <int, List<CyclePoint>>{};
    for (final point in points) {
      groups.putIfAbsent(point.day ~/ size, () => []).add(point);
    }
    return [
      for (final group in groups.keys.toList()..sort())
        (
          fromDay: group * size,
          toDay: group * size + size - 1,
          average: _average(groups[group]!),
          entries: groups[group]!.length,
        ),
    ];
  }

  static int? _onset(
    List<CurvePoint> curve,
    List<CyclePoint> points,
    double length,
    int sign,
  ) {
    final baseline = _average(points.where((p) => !isLate(p.day, length)));
    int? onset;
    for (final point in curve.reversed) {
      if (sign * (point.average - baseline) < minChange) break;
      onset = point.fromDay;
    }
    return onset;
  }

  static double _average(Iterable<CyclePoint> points) =>
      points.fold<int>(0, (sum, p) => sum + p.score) / points.length;

  static double _median(List<int> sorted) {
    final middle = sorted.length ~/ 2;
    return sorted.length.isOdd
        ? sorted[middle].toDouble()
        : (sorted[middle - 1] + sorted[middle]) / 2;
  }

  /// Calendar days, so that neither the time of day nor a change to daylight
  /// saving time shifts the count.
  static int _days(DateTime from, DateTime to) => DateTime.utc(
    to.year,
    to.month,
    to.day,
  ).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
}
