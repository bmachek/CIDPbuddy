import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cidpbuddy/core/database/connection/connection_native.dart';
import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/features/settings/services/backup_service.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = BackupService();

  late Directory root;
  late Directory docs;
  late Directory target;

  File doc(String name) => File(p.join(docs.path, name));

  AppDatabase open() => AppDatabase.forTesting(openConnection());

  Future<void> addMed(AppDatabase db, String name) => db
      .into(db.medications)
      .insert(MedicationsCompanion.insert(name: name, unit: 'g'));

  Future<List<String>> medNames(AppDatabase db) async => [
    for (final m in await db.getAllMedications()) m.name,
  ];

  Uint8List zip(Map<String, List<int>> files) {
    final archive = Archive();
    files.forEach(
      (name, bytes) => archive.addFile(ArchiveFile.bytes(name, bytes)),
    );
    return ZipEncoder().encodeBytes(archive);
  }

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    root = await Directory.systemTemp.createTemp('backup_test_');
    docs = await Directory(p.join(root.path, 'docs')).create();
    target = await Directory(p.join(root.path, 'target')).create();
    messenger.setMockMethodCallHandler(
      pathChannel,
      (call) async => call.method == 'getApplicationDocumentsDirectory'
          ? docs.path
          : root.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async => null,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      'auto_backup_enabled': true,
      'backup_destination_kind': 'local',
      'backup_directory_path': target.path,
    });
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await AppDatabase.resetForTesting();
    messenger.setMockMethodCallHandler(pathChannel, null);
    await root.delete(recursive: true);
  });

  test('a backup restores the data and the photos', () async {
    var db = open();
    await addMed(db, 'Hizentra');
    await doc('charge_1.jpg').writeAsString('photo');
    final result = await service.runBackup(manual: true);
    expect(result.error, isNull);

    await addMed(db, 'Added later');
    await doc('charge_1.jpg').delete();

    final backup = (await service.getAvailableBackups()).single;
    final staged = await service.prepareRestore(backup);
    expect(staged, isNotNull);
    // Nothing has changed until the restore is committed.
    expect(await medNames(db), ['Hizentra', 'Added later']);

    await AppDatabase.resetForTesting();
    expect(await service.commitRestore(staged!), isTrue);
    db = open();
    expect(await medNames(db), ['Hizentra']);
    expect(await doc('charge_1.jpg').readAsString(), 'photo');
    expect(
      docs.listSync().map((f) => p.basename(f.path)),
      unorderedEquals(['igkeeper.sqlite', 'charge_1.jpg']),
    );
  });

  test('the snapshot keeps the schema version', () async {
    final db = open();
    await addMed(db, 'Hizentra');
    final copy = File(p.join(root.path, 'copy.sqlite'));
    await db.writeSnapshot(copy.path);
    await AppDatabase.resetForTesting();
    final restored = AppDatabase.forTesting(NativeDatabase(copy));
    final row = await restored.customSelect('PRAGMA user_version').getSingle();
    expect(row.data.values.single, restored.schemaVersion);
  });

  test('a ZIP that is not a backup is refused', () async {
    expect(
      await service.stageRestore(
        zip({
          'a.txt': [1],
        }),
      ),
      isNull,
    );
    expect(
      await service.stageRestore(
        zip({'igkeeper.sqlite': utf8.encode('no database' * 20)}),
      ),
      isNull,
    );
    final notAZip = File(p.join(root.path, 'x.zip'))..writeAsStringSync('no');
    expect(await service.prepareRestoreFromPath(notAZip.path), isNull);
  });

  test('entries outside the documents folder are ignored', () async {
    final db = open();
    await addMed(db, 'Hizentra');
    final copy = File(p.join(root.path, 'copy.sqlite'));
    await db.writeSnapshot(copy.path);
    await AppDatabase.resetForTesting();

    final staged = await service.stageRestore(
      zip({
        'igkeeper.sqlite': copy.readAsBytesSync(),
        '../evil.xml': [1],
        '../charge_1.jpg': [1],
        p.join(root.path, 'absolute.xml'): [1],
        'other.txt': [1],
      }),
    );
    expect(await service.commitRestore(staged!), isTrue);
    expect(docs.listSync().map((f) => p.basename(f.path)), ['igkeeper.sqlite']);
    expect(File(p.join(root.path, 'evil.xml')).existsSync(), isFalse);
    expect(File(p.join(root.path, 'charge_1.jpg')).existsSync(), isFalse);
    expect(File(p.join(root.path, 'absolute.xml')).existsSync(), isFalse);
  });

  test('a restore that fails half-way puts the old data back', () async {
    var db = open();
    await addMed(db, 'Hizentra');
    final copy = File(p.join(root.path, 'copy.sqlite'));
    await db.writeSnapshot(copy.path);
    await addMed(db, 'Current');
    await AppDatabase.resetForTesting();

    final staged = await service.stageRestore(
      zip({
        'igkeeper.sqlite': copy.readAsBytesSync(),
        'charge_1.jpg': [1],
      }),
    );
    // A folder in the way makes placing the photo fail.
    await Directory(doc('charge_1.jpg').path).create();
    expect(await service.commitRestore(staged!), isFalse);

    db = open();
    expect(await medNames(db), ['Hizentra', 'Current']);
  });

  test('a restore cut off by a crash is undone on the next start', () async {
    await addMed(open(), 'Hizentra');
    await AppDatabase.resetForTesting();
    await doc(
      'igkeeper.sqlite',
    ).rename('${doc('igkeeper.sqlite').path}.before_restore');

    expect(await medNames(open()), ['Hizentra']);
  });

  test('automatic runs with backups off are no failure', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    for (var i = 0; i < 3; i++) {
      expect((await service.runBackup()).skipped, isTrue);
    }
    final status = await service.getStatus();
    expect(status.consecutiveFailures, 0);
    expect(status.lastError, isNull);
  });
}
