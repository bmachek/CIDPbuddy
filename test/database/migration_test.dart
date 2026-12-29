import 'dart:io';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// What each schema version added, newest first. Undoing these steps turns a
/// current database back into the one an old release left on the phone.
const _undo = <int, List<String>>{
  15: ['DROP TABLE planning_zones'],
  14: ['ALTER TABLE pending_orders DROP COLUMN confirmed_at'],
  13: ['ALTER TABLE accessories DROP COLUMN min_stock'],
  12: [
    'ALTER TABLE medications DROP COLUMN dosage',
    'ALTER TABLE infusion_log DROP COLUMN photo_path',
  ],
  11: [
    'ALTER TABLE medications DROP COLUMN created_at',
    'ALTER TABLE medications DROP COLUMN discontinued_at',
  ],
  10: ['ALTER TABLE medication_accessories DROP COLUMN is_mandatory'],
  9: [
    'ALTER TABLE medications DROP COLUMN track_batch_number',
    'ALTER TABLE medications DROP COLUMN track_weight',
    'ALTER TABLE medications DROP COLUMN use_timer',
  ],
  7: [
    'ALTER TABLE medications DROP COLUMN package_size',
    'ALTER TABLE accessories DROP COLUMN package_size',
  ],
  6: ['DROP TABLE pending_order_items'],
  5: ['DROP TABLE pending_orders'],
  4: [
    'ALTER TABLE infusion_log DROP COLUMN body_weight',
    'ALTER TABLE planned_infusions DROP COLUMN body_weight',
  ],
  3: [
    'ALTER TABLE medications DROP COLUMN type',
    'ALTER TABLE infusion_schedules DROP COLUMN intake_times',
  ],
  2: [
    'ALTER TABLE planned_infusions DROP COLUMN schedule_id',
    'DROP TABLE infusion_schedules',
  ],
};

Future<Map<String, Set<String>>> _columns(AppDatabase db) async {
  final result = <String, Set<String>>{};
  for (final table in db.allTables) {
    final rows = await db
        .customSelect('PRAGMA table_info(${table.actualTableName})')
        .get();
    result[table.actualTableName] = {
      for (final row in rows) row.read<String>('name'),
    };
  }
  return result;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('migration_'));
  tearDown(() async {
    await AppDatabase.resetForTesting();
    await dir.delete(recursive: true);
  });

  for (var version = 1; version < 15; version++) {
    test('a version $version database opens with its data', () async {
      final file = File('${dir.path}/old.sqlite');
      final current = AppDatabase.forTesting(NativeDatabase(file));
      await current
          .into(current.medications)
          .insert(MedicationsCompanion.insert(name: 'Hizentra', unit: 'g'));
      final expected = await _columns(current);
      for (final step in _undo.entries.where((e) => e.key > version)) {
        for (final sql in step.value) {
          await current.customStatement(sql);
        }
      }
      await current.customStatement('PRAGMA user_version = $version');
      await current.close();

      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      expect((await upgraded.getAllMedications()).single.name, 'Hizentra');
      expect(await _columns(upgraded), expected);
    });
  }
}
