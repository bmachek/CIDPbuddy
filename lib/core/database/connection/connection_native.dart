import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'restore_files.dart';

QueryExecutor openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'igkeeper.sqlite'));
    // The app died in the middle of a restore: the old database was moved
    // aside, the new one never arrived. Take the old one back.
    if (!await file.exists()) {
      for (final suffix in ['-wal', '-shm', '-journal', '']) {
        final aside = File('${file.path}$suffix$restoreAsideSuffix');
        if (await aside.exists()) await aside.rename('${file.path}$suffix');
      }
    }
    return NativeDatabase(
      file,
      // The app, the background service and the WorkManager worker each hold
      // their own connection. Without a timeout, whoever comes second while
      // another one writes (or a backup snapshot is taken) fails immediately
      // with "database is locked" instead of waiting a moment.
      setup: (db) => db.execute('PRAGMA busy_timeout = 5000'),
    );
  });
}
