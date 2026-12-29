import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../database/database.dart';

/// Keeps the plan at the same time of day when the phone changes its time
/// zone. See [PlanningZones] for why the zone has to be remembered.
class PlanTimeZone {
  PlanTimeZone(this._db);

  final AppDatabase _db;

  static const String _offsetPrefix = 'offset:';

  /// Asks the platform for the name of the current zone.
  @visibleForTesting
  static Future<String> Function() platformZone = _askPlatform;

  @visibleForTesting
  static void resetPlatformZone() => platformZone = _askPlatform;

  static Future<String> _askPlatform() async =>
      (await FlutterTimezone.getLocalTimezone()).identifier;

  /// Moves the plan to the current zone if necessary. Returns whether dates
  /// calculated now match the stored ones.
  Future<bool> follow() async {
    final current = await _current();
    if (current == null) {
      // Unknown, as it can be in the background. As long as the clock runs as
      // it does in the zone of the plan, nothing has to move.
      final planned = await _db.getPlanningZone();
      return planned == null || _offsetNow(planned) == _localOffset;
    }
    await _db.movePlanToZone(current, _sameWallTime);
    return true;
  }

  Future<bool> hasChanged() async {
    final planned = await _db.getPlanningZone();
    final current = await _current();
    return planned != null && current != null && planned != current;
  }

  static Duration get _localOffset => DateTime.now().timeZoneOffset;

  /// The current zone, or null while it cannot be told.
  static Future<String?> _current() async {
    final String name;
    try {
      name = await platformZone();
    } catch (e) {
      debugPrint('PlanTimeZone: current time zone unavailable: $e');
      return null;
    }
    if (_location(name) == null) {
      // A zone set by hand, such as "GMT+02:00".
      return '$_offsetPrefix${_localOffset.inMinutes}';
    }
    // Right after a change, Dart may still be using the previous zone. Dates
    // calculated now would be wrong for either.
    return _offsetNow(name) == _localOffset ? name : null;
  }

  static tz.Location? _location(String name) {
    if (!tz.timeZoneDatabase.isInitialized) tz.initializeTimeZones();
    return tz.timeZoneDatabase.locations[name];
  }

  static Duration? _fixedOffset(String zone) {
    if (!zone.startsWith(_offsetPrefix)) return null;
    final minutes = int.tryParse(zone.substring(_offsetPrefix.length));
    return minutes == null ? null : Duration(minutes: minutes);
  }

  static Duration? _offsetNow(String zone) {
    final location = _location(zone);
    return location == null
        ? _fixedOffset(zone)
        : tz.TZDateTime.now(location).timeZoneOffset;
  }

  /// What the clock showed in [from] at [date], as a local date.
  static DateTime _sameWallTime(DateTime date, String from) {
    final location = _location(from);
    final fixed = _fixedOffset(from);
    final DateTime wall;
    if (location != null) {
      wall = tz.TZDateTime.from(date, location);
    } else if (fixed != null) {
      wall = date.toUtc().add(fixed);
    } else {
      return date;
    }
    return DateTime(
      wall.year,
      wall.month,
      wall.day,
      wall.hour,
      wall.minute,
      wall.second,
    );
  }
}
