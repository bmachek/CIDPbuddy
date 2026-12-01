import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'package:archive/archive_io.dart';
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
import '../../../core/l10n/l10n_ext.dart';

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
  BackupResult.ok(this.fileName) : success = true, error = null;
  BackupResult.fail(this.error) : success = false, fileName = null;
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

  /// Picks an Android SAF tree (cloud or local) — preferred path on Android.
  Future<BackupDestination?> pickSafBackupDirectory() async {
    if (!Platform.isAndroid) return null;
    try {
      final util = SafUtil();
      final dir = await util.pickDirectory(
        writePermission: true,
        persistablePermission: true,
      );
      if (dir == null) return null;
      final destination = SafDestination(dir.uri, displayName: dir.name);
      // Verify before persisting — confirms the grant is actually usable.
      final err = await destination.verifyAccess();
      if (err != null) return null;
      await destination.persist();
      await _resetFailureState();
      return destination;
    } catch (e) {
      return null;
    }
  }

  /// Plain filesystem directory — used on desktop or as Android fallback.
  ///
  /// On iOS this does NOT open a folder picker: `file_picker`'s directory
  /// picker there can't grant durable write access (see
  /// [BackupDestination.provisionAppInternal]), so we instead (re)provision
  /// the app-internal backup folder. This still lets the "Ordner erneut
  /// wählen" retry button recover from a deleted/corrupted internal folder.
  /// The durable iOS pick is [pickBookmarkBackupDirectory].
  Future<BackupDestination?> pickLocalBackupDirectory() async {
    try {
      if (Platform.isIOS) {
        final destination = await BackupDestination.provisionAppInternal();
        final err = await destination.verifyAccess();
        if (err != null) return null;
        await destination.persist();
        await _resetFailureState();
        return destination;
      }
      // file_picker 13.4 deprecates this for pickDirectory(), which returns a
      // content:// tree URI on Android. LocalDestination needs a filesystem
      // path, and Android reaches this picker too, so switching means moving
      // Android to a SAF destination first — a behaviour change of its own.
      // ignore: deprecated_member_use
      final selected = await FilePicker.getDirectoryPath();
      if (selected == null) return null;
      final destination = LocalDestination(selected);
      final err = await destination.verifyAccess();
      if (err != null) return null;
      await destination.persist();
      await _resetFailureState();
      return destination;
    } catch (e) {
      return null;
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
  /// [pickLocalBackupDirectory]) into Files/iCloud Drive/AirDrop/etc. Once a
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
    await prefs.setString(_kLastAttempt, DateTime.now().toIso8601String());

    final dest = await BackupDestination.load();
    if (dest == null) {
      return _recordFailure(prefs, l10n.backupNoDestination);
    }

    if (!manual && !(prefs.getBool(kAutoBackupEnabled) ?? false)) {
      return BackupResult.fail(l10n.backupAutoDisabled);
    }

    // Skip if a recent success exists, but only for automatic runs.
    if (!manual) {
      final lastSuccess = _readDate(prefs, kLastBackupTime);
      if (lastSuccess != null &&
          DateTime.now().difference(lastSuccess) < _autoMinInterval) {
        return BackupResult.fail(l10n.backupSkippedRecent);
      }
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

  /// Builds the backup archive in memory. Includes the SQLite DB plus any
  /// `charge_*` photos in the documents dir.
  Future<Uint8List> _buildZipInMemory() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final dbFile = File(p.join(dbFolder.path, 'igkeeper.sqlite'));
    if (!await dbFile.exists()) {
      throw StateError('Source database not found.');
    }

    final tempDir = await getTemporaryDirectory();
    final tempZipPath = p.join(
      tempDir.path,
      'cidp_backup_${DateTime.now().microsecondsSinceEpoch}.zip',
    );

    final encoder = ZipFileEncoder();
    encoder.create(tempZipPath);
    try {
      await encoder.addFile(dbFile);
      // sqlite3 sidecar files — copy them too if present so the backup is
      // a complete snapshot even when WAL hasn't been checkpointed.
      for (final suffix in const ['-wal', '-shm']) {
        final side = File(p.join(dbFolder.path, 'igkeeper.sqlite$suffix'));
        if (await side.exists()) {
          await encoder.addFile(side);
        }
      }
      final entries = await dbFolder.list().toList();
      for (final f in entries.whereType<File>()) {
        final name = p.basename(f.path);
        if (name.startsWith('charge_')) {
          await encoder.addFile(f);
        }
      }
    } finally {
      // archive 4: close() is async and writes the central directory and
      // flushes the file; reading the zip before it completes would yield a
      // truncated backup.
      await encoder.close();
    }

    final tempZip = File(tempZipPath);
    final bytes = await tempZip.readAsBytes();
    try {
      await tempZip.delete();
    } catch (_) {
      /* best-effort */
    }
    return bytes;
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

  /// Restores the given backup atomically: the destination DB file is replaced
  /// only after a successful, fully written `.tmp` copy.
  Future<bool> restoreFromZippedBackup(BackupFile backup) async {
    try {
      final dest = await BackupDestination.load();
      if (dest == null) return false;
      final bytes = await dest.readBackup(backup);
      if (bytes.isEmpty) return false;
      return await _restoreFromZipBytes(bytes);
    } catch (e) {
      return false;
    }
  }

  /// Restores from a locally-accessible ZIP file path (e.g. picked via
  /// FilePicker). Useful when the configured backup destination doesn't list
  /// the file — the user can point directly at any igkeeper backup ZIP.
  Future<bool> restoreFromZipPath(String filePath) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      if (bytes.isEmpty) return false;
      return await _restoreFromZipBytes(bytes);
    } catch (e) {
      return false;
    }
  }

  Future<bool> _restoreFromZipBytes(Uint8List bytes) async {
    final archive = ZipDecoder().decodeBytes(bytes);
    final dbFolder = await getApplicationDocumentsDirectory();
    bool dbRestored = false;

    final staged = <File>[];
    try {
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final data = entry.content;
        final outPath = p.join(dbFolder.path, entry.name);
        final tmp = File('$outPath.restore_tmp');
        await tmp.writeAsBytes(data, flush: true);
        staged.add(tmp);
      }
      for (final tmp in staged) {
        final finalPath = tmp.path.substring(
          0,
          tmp.path.length - '.restore_tmp'.length,
        );
        final finalFile = File(finalPath);
        if (await finalFile.exists()) await finalFile.delete();
        await tmp.rename(finalPath);
        if (p.basename(finalPath) == 'igkeeper.sqlite') dbRestored = true;
      }
    } catch (e) {
      for (final tmp in staged) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }

    return dbRestored;
  }

  /// Legacy "share the raw .sqlite" feature — kept for export-via-share.
  Future<void> exportDatabase() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final dbFile = File(p.join(dbFolder.path, 'igkeeper.sqlite'));
    if (!await dbFile.exists()) return;

    final tempDir = await getTemporaryDirectory();
    final backupPath = p.join(tempDir.path, 'igkeeper_backup.sqlite');
    final tempFile = await dbFile.copy(backupPath);

    final l10n = await LocaleProvider.l10nForBackground();
    final locale = await LocaleProvider.resolveForBackground();
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(tempFile.path)],
        subject: l10n.shareBackupSubject,
        text: l10n.shareBackupText(
          AppDateFormat.dateIn(locale.toLanguageTag(), DateTime.now()),
        ),
      ),
    );
  }

  /// Legacy single-file import via FilePicker (e.g. from older exports).
  Future<bool> importDatabase() async {
    final pickedPath = (await FilePicker.pickFile())?.path;
    if (pickedPath == null) return false;
    final pickedFile = File(pickedPath);
    final dbFolder = await getApplicationDocumentsDirectory();
    final dbFile = File(p.join(dbFolder.path, 'igkeeper.sqlite'));
    final tmp = File('${dbFile.path}.restore_tmp');
    await pickedFile.copy(tmp.path);
    if (await dbFile.exists()) await dbFile.delete();
    await tmp.rename(dbFile.path);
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
