import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';
import 'backup_service.dart';
import '../../../core/database/database.dart';
import '../../../core/services/scheduler_service.dart';
import '../../reminders/services/notification_service.dart';

/// Unique periodic-task identifiers used by WorkManager.
const String kBackupPeriodicTaskName = 'cidpbuddy_periodic_backup';
const String kBackupPeriodicTaskUniqueName = 'cidpbuddy_periodic_backup_v1';

const String kMissedCheckTaskName = 'cidpbuddy_missed_check';
const String kMissedCheckTaskUniqueName = 'cidpbuddy_missed_check_v1';

/// Top-level dispatcher Flutter spawns inside the WorkManager isolate.
///
/// Must be a top-level / static function and tagged `vm:entry-point` so the
/// AOT compiler keeps the symbol.
///
/// The identifier handed in differs per platform: Android passes the *task*
/// name, iOS the BGTask identifier, which is the *unique* name. Matching only
/// the task name meant every iOS wake-up — the missed-treatment check
/// included — fell through to the backup branch below.
@pragma('vm:entry-point')
void backupCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      if (task == kMissedCheckTaskName || task == kMissedCheckTaskUniqueName) {
        return await _runMissedTreatmentsCheck();
      }

      final result = await BackupService().runBackup();
      // Returning false signals WorkManager to apply backoff and retry.
      // A skipped run is done: retrying would only skip again.
      return result.success || result.skipped;
    } catch (e) {
      return false;
    }
  });
}

/// Runs in the WorkManager isolate — checks for missed treatments and shows
/// a notification if any are found. Works even when the app is fully closed.
Future<bool> _runMissedTreatmentsCheck() async {
  try {
    final notifService = NotificationService();
    await notifService.init(isBackground: true);
    final db = AppDatabase();
    final scheduler = SchedulerService(db);
    await scheduler.checkMissedTreatments();
    return true;
  } catch (e) {
    return false;
  }
}

/// Helpers for the foreground process to manage the periodic registration.
class BackupScheduler {
  /// Initialize WorkManager. Safe to call multiple times.
  static Future<void> init() async {
    await Workmanager().initialize(backupCallbackDispatcher);
  }

  /// Register (or replace) the periodic backup task. Android's minimum
  /// interval is 15 minutes; we ask for 6 hours. The task itself skips
  /// when a recent backup already exists (see `BackupService._autoMinInterval`).
  ///
  /// On iOS this submits a BGAppRefreshTaskRequest for
  /// [kBackupPeriodicTaskUniqueName]; the frequency and the constraints below
  /// are Android-only. The iOS interval is set where the task is registered
  /// (AppDelegate.swift), and iOS treats it as a lower bound it may ignore —
  /// which is why the in-app trigger in AppDatabase._setupAutoBackup stays.
  static Future<void> enable() async {
    await Workmanager().registerPeriodicTask(
      kBackupPeriodicTaskUniqueName,
      kBackupPeriodicTaskName,
      frequency: const Duration(hours: 6),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      constraints: Constraints(
        networkType: NetworkType.notRequired,
        requiresBatteryNotLow: true,
      ),
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 30),
    );
  }

  static Future<void> disable() async {
    await Workmanager().cancelByUniqueName(kBackupPeriodicTaskUniqueName);
  }

  /// Sync the WorkManager registration with current SharedPreferences state.
  /// Call this from `main()` and after the user toggles auto-backup.
  static Future<void> syncFromPrefs() async {
    final status = await BackupService().getStatus();
    if (status.enabled && status.destination != null) {
      await enable();
    } else {
      await disable();
    }
  }

  /// Registers a periodic WorkManager task that checks for missed treatments
  /// and fires a notification even when the app is fully closed (not just backgrounded).
  /// Android's minimum interval is 15 minutes; we use 2 hours.
  static Future<void> enableMissedCheck() async {
    await Workmanager().registerPeriodicTask(
      kMissedCheckTaskUniqueName,
      kMissedCheckTaskName,
      frequency: const Duration(hours: 2),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.notRequired),
    );
  }
}
