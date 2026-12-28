import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:saf_util/saf_util.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../reminders/services/notification_service.dart';
import 'backup_destination.dart';
import '../../../core/l10n/locale_provider.dart';
import '../../../core/database/connection/restore_files.dart';
import '../../../core/database/database.dart';
import '../../diary/services/label_photos.dart';

export 'backup_destination.dart'
    show
        BackupFile,
        BackupDestination,
        BookmarkDestination,
        DestinationKind,
        LocalDestination,
        SafDestination;

/// Outcome of a destination pick. A cancelled pick and a failed one both
/// leave the destination untouched, but only one of them is worth telling the
/// patient about — "Verbindung fehlgeschlagen" after a deliberate Cancel is
/// exactly the kind of message that makes someone doubt their backups.
class DestinationPickResult {
  const DestinationPickResult.picked(BackupDestination this.destination)
    : cancelled = false;
  const DestinationPickResult.cancelled()
    : destination = null,
      cancelled = true;
  const DestinationPickResult.failed() : destination = null, cancelled = false;

  final BackupDestination? destination;
  final bool cancelled;
}

/// Result of a backup attempt — used by UI / WorkManager / reliability check.
class BackupResult {
  final bool success;
  final String? error;
  final String? fileName;

  /// Nothing was done because nothing was due (automatic backups are off, or a
  /// recent one exists). Not a success, but nothing to retry or warn about.
  final bool skipped;

  BackupResult.ok(this.fileName)
    : success = true,
      error = null,
      skipped = false;
  BackupResult.fail(this.error)
    : success = false,
      fileName = null,
      skipped = false;
  BackupResult.skipped(this.error)
    : success = false,
      fileName = null,
      skipped = true;
}

/// A backup that was read, checked and unpacked, but not put in place yet.
/// Produced by [BackupService.prepareRestore]; the current data is untouched
/// until [BackupService.commitRestore].
class StagedRestore {
  const StagedRestore._(this.stagingDir, this.targetDir);

  final Directory stagingDir;
  final Directory targetDir;
}

/// Snapshot of the current backup configuration + state for UI display.
class BackupStatus {
  final bool enabled;
  final BackupDestination? destination;
  final DateTime? lastSuccess;
  final DateTime? lastAttempt;
  final String? lastError;
  final int consecutiveFailures;

  const BackupStatus({
    required this.enabled,
    required this.destination,
    required this.lastSuccess,
    required this.lastAttempt,
    required this.lastError,
    required this.consecutiveFailures,
  });

  bool get isHealthy =>
      destination != null && lastError == null && consecutiveFailures == 0;
}

class BackupService {
  // Pref keys (kept compatible with previous releases for upgrade path).
  static const String kAutoBackupEnabled = 'auto_backup_enabled';
  static const String kBackupDirectoryPath = 'backup_directory_path';
  static const String kBackupIsSaf = 'backup_is_saf';
  static const String kLastBackupTime = 'last_backup_time';
  // New state keys.
  static const String _kLastAttempt = 'backup_last_attempt_at';
  static const String _kLastError = 'backup_last_error';
  static const String _kConsecutiveFailures = 'backup_consecutive_failures';

  /// Number of consecutive failures before we surface a notification.
  static const int _failureNotifyThreshold = 2;

  /// Skip an automatic backup if a successful one happened more recently than
  /// this. Manual ("Test now") backups bypass this.
  static const Duration _autoMinInterval = Duration(hours: 6);

  /// Keep this many of the most recent backups; older ones are pruned.
  static const int _retainCount = 5;

  static final BackupService _instance = BackupService._();
  factory BackupService() => _instance;
  BackupService._();

  // ---------------------------------------------------------------- Status

  Future<BackupStatus> getStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final dest = await BackupDestination.load();
    return BackupStatus(
      enabled: prefs.getBool(kAutoBackupEnabled) ?? false,
      destination: dest,
      lastSuccess: _readDate(prefs, kLastBackupTime),
      lastAttempt: _readDate(prefs, _kLastAttempt),
      lastError: prefs.getString(_kLastError),
      consecutiveFailures: prefs.getInt(_kConsecutiveFailures) ?? 0,
    );
  }

  Future<void> setEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kAutoBackupEnabled, enabled);
  }

  DateTime? _readDate(SharedPreferences prefs, String key) {
    final s = prefs.getString(key);
    if (s == null) return null;
    return DateTime.tryParse(s);
  }

  // ---------------------------------------------------- Destination picking

  /// Picks an Android SAF tree (cloud or local). Unlike a plain path, the grant
  /// covers files written by an earlier installation, so backups can still be
  /// listed after a reinstall — and it is the only way to reach cloud folders.
  Future<DestinationPickResult> _pickSafBackupDirectory() async {
    try {
      final util = SafUtil();
      final dir = await util.pickDirectory(
        writePermission: true,
        persistablePermission: true,
      );
      if (dir == null) return const DestinationPickResult.cancelled();
      final destination = SafDestination(dir.uri, displayName: dir.name);
      // Verify before persisting — confirms the grant is actually usable.
      final err = await destination.verifyAccess();
      if (err != null) return const DestinationPickResult.failed();
      await destination.persist();
      await _resetFailureState();
      return DestinationPickResult.picked(destination);
    } catch (e) {
      return const DestinationPickResult.failed();
    }
  }

  /// Picks where backups go: a SAF tree on Android, a plain directory on
  /// desktop.
  ///
  /// On iOS this does NOT open a folder picker: `file_picker`'s directory
  /// picker there can't grant durable write access (see
  /// [BackupDestination.provisionAppInternal]), so we instead (re)provision
  /// the app-internal backup folder. This still lets the "Ordner erneut
  /// wählen" retry button recover from a deleted/corrupted internal folder.
  /// The durable iOS pick is [pickBookmarkBackupDirectory].
  Future<DestinationPickResult> pickBackupDirectory() async {
    if (Platform.isAndroid) return _pickSafBackupDirectory();
    try {
      final BackupDestination destination;
      if (Platform.isIOS) {
        destination = await BackupDestination.provisionAppInternal();
      } else {
        // file_picker 13.4 deprecates this for pickDirectory(). Only desktop
        // gets here, where a plain path is exactly what LocalDestination needs.
        // ignore: deprecated_member_use
        final selected = await FilePicker.getDirectoryPath();
        if (selected == null) return const DestinationPickResult.cancelled();
        destination = LocalDestination(selected);
      }
      final err = await destination.verifyAccess();
      if (err != null) return const DestinationPickResult.failed();
      await destination.persist();
      await _resetFailureState();
      return DestinationPickResult.picked(destination);
    } catch (e) {
      return const DestinationPickResult.failed();
    }
  }

  /// iOS only: lets the patient pick a folder in the Files app and keeps a
  /// security-scoped bookmark for it, so backups land outside the app sandbox
  /// — and keep landing there without anyone opening the app or tapping a
  /// share sheet. iCloud Drive, Nextcloud, Dropbox and a plugged-in drive all
  /// show up in that picker, so this is also the automatic export.
  Future<DestinationPickResult> pickBookmarkBackupDirectory() async {
    if (!Platform.isIOS) return const DestinationPickResult.failed();
    try {
      final destination = await BookmarkDestination.pick();
      if (destination == null) return const DestinationPickResult.cancelled();
      // Verify before persisting — proves the bookmark is actually usable
      // rather than just well-formed.
      final err = await destination.verifyAccess();
      if (err != null) return const DestinationPickResult.failed();
      await destination.persist();
      await _resetFailureState();
      return DestinationPickResult.picked(destination);
    } catch (e) {
      return const DestinationPickResult.failed();
    }
  }

  /// Shares the most recent backup file via the OS share sheet — the manual
  /// way to get a copy out of the app-internal folder on iOS (see
  /// [pickBackupDirectory]) into Files/iCloud Drive/AirDrop/etc. Once a
  /// folder has been picked with [pickBookmarkBackupDirectory] the backups
  /// are already out there, and this is only a convenience.
  ///
  /// [sharePositionOrigin] anchors the iPad popover. share_plus's iOS side
  /// treats `popoverPresentationController` as non-null on iPhone too (not
  /// just iPad) on some iOS versions, so omitting this origin makes the
  /// native call fail with a "sharePositionOrigin must be set" error on
  /// *any* device — silently, since nothing here used to catch it.
  Future<bool> shareLatestBackup({Rect? sharePositionOrigin}) async {
    try {
      final dest = await BackupDestination.load();
      if (dest == null) return false;
      final backups = await dest.listBackups();
      if (backups.isEmpty) return false;
      final latest = backups.first;
      final bytes = await dest.readBackup(latest);
      final tempDir = await getTemporaryDirectory();
      final tempFile = await File(
        p.join(tempDir.path, latest.name),
      ).writeAsBytes(bytes, flush: true);
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [XFile(tempFile.path)],
          subject: 'CIDP Buddy Backup',
          sharePositionOrigin: sharePositionOrigin,
        ),
      );
      return result.status != ShareResultStatus.unavailable;
    } catch (e) {
      return false;
    }
  }

  Future<void> clearDestination() async {
    await BackupDestination.clear();
    await _resetFailureState();
  }

  // ------------------------------------------------------------ Run backup

  /// Runs a backup. Used by the in-app debounce, the WorkManager periodic
  /// task, and the manual "Backup jetzt testen" button.
  ///
  /// Always updates state; surfaces a failure notification once
  /// [_failureNotifyThreshold] consecutive failures are reached.
  Future<BackupResult> runBackup({bool manual = false}) async {
    // Runs from the settings screen, the periodic sync and the WorkManager
    // worker alike, so the locale comes from storage rather than a context.
    final l10n = await LocaleProvider.l10nForBackground();
    final prefs = await SharedPreferences.getInstance();

    // Automatic runs are triggered after every data change, whether or not the
    // patient uses backups — so check that first, before anything can count
    // as a failure.
    if (!manual) {
      if (!(prefs.getBool(kAutoBackupEnabled) ?? false)) {
        return BackupResult.skipped(l10n.backupAutoDisabled);
      }
      final lastSuccess = _readDate(prefs, kLastBackupTime);
      if (lastSuccess != null &&
          DateTime.now().difference(lastSuccess) < _autoMinInterval) {
        return BackupResult.skipped(l10n.backupSkippedRecent);
      }
    }

    await prefs.setString(_kLastAttempt, DateTime.now().toIso8601String());

    final dest = await BackupDestination.load();
    if (dest == null) {
      return _recordFailure(prefs, l10n.backupNoDestination);
    }

    final verifyError = await dest.verifyAccess();
    if (verifyError != null) {
      return _recordFailure(prefs, verifyError);
    }

    try {
      final fileName = _generateFileName();
      final zipBytes = await _buildZipInMemory();

      await dest.writeBackup(fileName, zipBytes);
      await _pruneOldBackups(dest);

      await prefs.setString(kLastBackupTime, DateTime.now().toIso8601String());
      await prefs.remove(_kLastError);
      await prefs.setInt(_kConsecutiveFailures, 0);
      // If we previously notified about failure, clear the badge.
      await NotificationService().cancelBackupFailureNotification();
      return BackupResult.ok(fileName);
    } catch (e) {
      return _recordFailure(prefs, l10n.backupWriteError('$e'));
    }
  }

  Future<BackupResult> _recordFailure(
    SharedPreferences prefs,
    String error,
  ) async {
    final failures = (prefs.getInt(_kConsecutiveFailures) ?? 0) + 1;
    await prefs.setInt(_kConsecutiveFailures, failures);
    await prefs.setString(_kLastError, error);
    if (failures >= _failureNotifyThreshold) {
      await NotificationService().showBackupFailureNotification(error);
    }
    return BackupResult.fail(error);
  }

  Future<void> _resetFailureState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kLastError);
    await prefs.setInt(_kConsecutiveFailures, 0);
    await NotificationService().cancelBackupFailureNotification();
  }

  String _generateFileName() {
    final ts = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    return 'cidpbuddy_backup_$ts.zip';
  }

  /// Builds the backup archive in memory: a snapshot of the database plus the
  /// label photos (`charge_*`) from the documents dir.
  Future<Uint8List> _buildZipInMemory() async {
    final docs = await getApplicationDocumentsDirectory();
    final tempDir = await (await getTemporaryDirectory()).createTemp(
      'cidp_backup_',
    );
    try {
      // Never copy the live file: another isolate may be half-way through a
      // write, and the damage would only show when the backup is needed.
      // VACUUM INTO writes a consistent copy from inside SQLite.
      final snapshot = File(p.join(tempDir.path, _dbFileName));
      await AppDatabase().writeSnapshot(snapshot.path);

      final zip = File(p.join(tempDir.path, 'backup.zip'));
      final encoder = ZipFileEncoder();
      encoder.create(zip.path);
      try {
        await encoder.addFile(snapshot);
        for (final f in (await docs.list().toList()).whereType<File>()) {
          if (LabelPhotos.isPhotoName(p.basename(f.path))) {
            await encoder.addFile(f);
          }
        }
      } finally {
        // archive 4: close() is async and writes the central directory and
        // flushes the file; reading the zip before it completes would yield a
        // truncated backup.
        await encoder.close();
      }
      return await zip.readAsBytes();
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        /* best-effort */
      }
    }
  }

  Future<void> _pruneOldBackups(BackupDestination dest) async {
    try {
      final list = await dest.listBackups();
      if (list.length <= _retainCount) return;
      final toDelete = list.skip(_retainCount).toList();
      for (final f in toDelete) {
        try {
          await dest.deleteBackup(f);
        } catch (_) {} // ignore: empty_catches
      }
    } catch (_) {} // ignore: empty_catches
  }

  // -------------------------------------------------- List & restore & legacy

  Future<List<BackupFile>> getAvailableBackups() async {
    final dest = await BackupDestination.load();
    if (dest == null) return [];
    try {
      return await dest.listBackups();
    } catch (e) {
      return [];
    }
  }

  static const String _dbFileName = 'igkeeper.sqlite';
  static const List<String> _dbSideFiles = [
    '$_dbFileName-wal',
    '$_dbFileName-shm',
    '$_dbFileName-journal',
  ];

  /// Reads a backup from the configured destination and unpacks it next to the
  /// current data. Returns null when it cannot be read or is not a backup.
  Future<StagedRestore?> prepareRestore(BackupFile backup) async {
    try {
      final dest = await BackupDestination.load();
      if (dest == null) return null;
      return await stageRestore(await dest.readBackup(backup));
    } catch (e) {
      return null;
    }
  }

  /// Like [prepareRestore], for a ZIP file path picked by hand. Useful when the
  /// configured backup destination doesn't list the file.
  Future<StagedRestore?> prepareRestoreFromPath(String filePath) async {
    try {
      return await stageRestore(await File(filePath).readAsBytes());
    } catch (e) {
      return null;
    }
  }

  /// Checks and unpacks a backup ZIP without touching the current data, so the
  /// database can stay open until it is certain there is something to restore.
  @visibleForTesting
  Future<StagedRestore?> stageRestore(Uint8List bytes) async {
    final archive = ZipDecoder().decodeBytes(bytes);
    final docs = await getApplicationDocumentsDirectory();

    // Only names a backup really contains. The ZIP may come from anywhere, and
    // an entry like `../shared_prefs/…` must not be followed out of the folder.
    final files = [
      for (final entry in archive)
        if (entry.isFile &&
            (entry.name == _dbFileName ||
                _dbSideFiles.contains(entry.name) ||
                LabelPhotos.isPhotoName(entry.name)))
          entry,
    ];
    final db = files.where((f) => f.name == _dbFileName).firstOrNull;
    if (db == null || !_isSqlite(db.content)) return null;

    // Inside the documents folder: renaming is only atomic within one volume.
    final staging = Directory(p.join(docs.path, '.restore_staging'));
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    try {
      for (final entry in files) {
        await File(
          p.join(staging.path, entry.name),
        ).writeAsBytes(entry.content, flush: true);
      }
    } catch (e) {
      await staging.delete(recursive: true);
      rethrow;
    }
    return StagedRestore._(staging, docs);
  }

  static bool _isSqlite(List<int> bytes) {
    const magic = 'SQLite format 3\u0000';
    return bytes.length >= 100 &&
        String.fromCharCodes(bytes.take(magic.length)) == magic;
  }

  /// Puts a prepared backup in place. The database must be closed. Returns
  /// false — with the previous database back in place — if that fails.
  Future<bool> commitRestore(StagedRestore staged) async {
    File target(String name) => File(p.join(staged.targetDir.path, name));
    File aside(String name) => target('$name$restoreAsideSuffix');

    // Move the current database aside, including its side files: a leftover
    // journal belongs to the old database and would corrupt the new one.
    final movedAside = <String>[];
    final placed = <String>[];
    try {
      for (final name in [_dbFileName, ..._dbSideFiles]) {
        if (await target(name).exists()) {
          await target(name).rename(aside(name).path);
          movedAside.add(name);
        }
      }
      // The database last: until it is there, everything can be undone.
      final files =
          (await staged.stagingDir.list().toList()).whereType<File>().toList()
            ..sort((a, b) {
              int rank(File f) => p.basename(f.path) == _dbFileName ? 1 : 0;
              return rank(a).compareTo(rank(b));
            });
      for (final file in files) {
        final name = p.basename(file.path);
        await file.rename(target(name).path);
        placed.add(name);
      }
    } catch (e) {
      for (final name in [_dbFileName, ..._dbSideFiles]) {
        try {
          if (movedAside.contains(name)) {
            await aside(name).rename(target(name).path);
          } else if (placed.contains(name)) {
            await target(name).delete();
          }
        } catch (_) {
          /* keep going: the other files still need to go back */
        }
      }
      return false;
    }

    for (final name in movedAside) {
      try {
        await aside(name).delete();
      } catch (_) {
        /* best-effort */
      }
    }
    try {
      await staged.stagingDir.delete(recursive: true);
    } catch (_) {
      /* best-effort */
    }
    return true;
  }

  // ---------------------------------------------------------- Compatibility

  /// Old call site (`tableUpdates().listen → autoBackup`) — kept so existing
  /// hookups continue to work, just delegates to [runBackup].
  Future<void> autoBackup() async {
    await runBackup(manual: false);
  }

  /// Checks once on app startup that the destination is still reachable, so
  /// a revoked SAF grant or a picked iOS folder that has since been deleted
  /// surfaces before the next scheduled WorkManager run rather than after it
  /// silently failed. Skips if a recent successful backup exists or if a
  /// failure is already recorded.
  ///
  /// Only the two destinations whose access can be taken away behind the
  /// app's back are worth the check; a plain local folder either exists or
  /// fails loudly on the next write.
  Future<void> checkDestinationAccessOnStartup() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool(kAutoBackupEnabled) ?? false)) return;
      final dest = await BackupDestination.load();
      if (dest == null ||
          (dest.kind != DestinationKind.saf &&
              dest.kind != DestinationKind.bookmark)) {
        return;
      }

      // Skip if already in a known error state — WorkManager handles retries.
      if (prefs.getString(_kLastError) != null) return;

      // Skip if a recent backup proves access still works.
      final lastSuccess = _readDate(prefs, kLastBackupTime);
      if (lastSuccess != null &&
          DateTime.now().difference(lastSuccess) < const Duration(hours: 12)) {
        return;
      }

      final error = await dest.verifyAccess();
      if (error != null) {
        await _recordFailure(prefs, error);
      }
    } catch (_) {} // ignore: empty_catches
  }
}
