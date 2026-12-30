import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:intl/intl.dart' show NumberFormat;
import '../../../core/database/database.dart';
import '../../../core/services/scheduler_service.dart';
import 'package:drift/drift.dart' show Value;
import '../../../core/l10n/locale_provider.dart';
import '../../../l10n/generated/app_localizations.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  // iOS registers notification actions via a category attached to the
  // request, unlike Android where actions are inlined per-notification.
  static const String treatmentReminderCategoryId =
      'treatment_reminder_actions';

  /// Translations for whichever isolate is calling.
  ///
  /// Notifications are posted from the UI isolate, the background service and
  /// the WorkManager worker alike, and only the first of those has a widget
  /// tree — so the locale is resolved from storage rather than from context.
  Future<AppLocalizations> get _l10n => LocaleProvider.l10nForBackground();

  Future<void> init({bool isBackground = false}) async {
    final l10n = await _l10n;
    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('notification_icon');
    final DarwinInitializationSettings darwinSettings =
        DarwinInitializationSettings(
          notificationCategories: [
            DarwinNotificationCategory(
              treatmentReminderCategoryId,
              actions: [
                DarwinNotificationAction.plain(
                  'complete_infusion',
                  l10n.actionDone,
                ),
                DarwinNotificationAction.plain(
                  'skip_infusion',
                  l10n.actionSkip,
                ),
              ],
            ),
          ],
        );

    final InitializationSettings initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
      // `initialize` throws when the entry for the current platform is missing.
      linux: LinuxInitializationSettings(defaultActionName: l10n.appTitle),
      windows: WindowsInitializationSettings(
        appName: l10n.appTitle,
        appUserModelId: 'de.fokuspunk.cidpbuddy',
        guid: '6f0d0a53-6c0e-4b0b-9c3e-2f7f5b1d8a41',
      ),
    );

    await _notificationsPlugin.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: _onNotificationResponse,
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );
    tz.initializeTimeZones();

    // Channel names and descriptions show up in Android's system settings, so
    // they are translated too. Re-creating a channel with an existing id
    // updates its name and description, which means a language change lands on
    // the next app start (importance, however, is fixed after creation).
    final AndroidNotificationChannel channel = AndroidNotificationChannel(
      'background_service',
      l10n.channelBackgroundService,
      description: l10n.channelBackgroundServiceDesc,
      importance: Importance.min,
    );

    final AndroidNotificationChannel stockChannel = AndroidNotificationChannel(
      'stock_warnings',
      l10n.channelStockWarnings,
      description: l10n.channelStockWarningsDesc,
      importance: Importance.high,
    );

    final AndroidNotificationChannel missedChannel = AndroidNotificationChannel(
      'missed_treatments',
      l10n.channelMissedIntakes,
      description: l10n.channelMissedIntakesDesc,
      importance: Importance.high,
    );

    final AndroidNotificationChannel backupFailureChannel =
        AndroidNotificationChannel(
          'backup_failures',
          l10n.channelBackupFailures,
          description: l10n.channelBackupFailuresDesc,
          importance: Importance.high,
        );
    final AndroidNotificationChannel backupWarningChannel =
        AndroidNotificationChannel(
          'backup_warnings',
          l10n.channelBackupWarnings,
          description: l10n.channelBackupWarningsDesc,
          importance: Importance.defaultImportance,
        );

    final AndroidNotificationChannel medRemindersChannel =
        AndroidNotificationChannel(
          'med_reminders',
          l10n.channelMedReminders,
          description: l10n.channelMedRemindersDesc,
          importance: Importance.max,
          enableVibration: true,
          playSound: true,
        );

    final AndroidNotificationChannel premedTimerChannel =
        AndroidNotificationChannel(
          'premed_timer',
          l10n.timerTitle,
          description: l10n.channelPremedTimerDesc,
          importance: Importance.high,
        );

    final androidPlugin = _notificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (androidPlugin != null) {
      await androidPlugin.createNotificationChannel(channel);
      await androidPlugin.createNotificationChannel(stockChannel);
      await androidPlugin.createNotificationChannel(missedChannel);
      await androidPlugin.createNotificationChannel(backupFailureChannel);
      await androidPlugin.createNotificationChannel(backupWarningChannel);
      await androidPlugin.createNotificationChannel(medRemindersChannel);
      await androidPlugin.createNotificationChannel(premedTimerChannel);
    }

    if (!isBackground) {
      try {
        final timeZoneInfo = await FlutterTimezone.getLocalTimezone();
        String timeZoneName = timeZoneInfo.identifier;

        // Handle weird results like "TimezoneInfo" or null
        if (timeZoneName.isEmpty || timeZoneName == "TimezoneInfo") {
          debugPrint(
            'NotificationService: Received invalid timezone string "$timeZoneName". Using fallback.',
          );
          timeZoneName = "Europe/Berlin";
        }

        try {
          tz.setLocalLocation(tz.getLocation(timeZoneName));
          debugPrint('NotificationService: Timezone set to $timeZoneName');
        } catch (e) {
          debugPrint(
            'NotificationService: Location "$timeZoneName" not found, falling back to UTC: $e',
          );
          tz.setLocalLocation(tz.UTC);
        }
      } catch (e) {
        debugPrint(
          'NotificationService: Error getting local timezone: $e. Falling back to UTC.',
        );
        tz.setLocalLocation(tz.UTC);
      }
    } else {
      // In background isolate, just default to UTC or keep existing
      // We don't need to query FlutterTimezone here as it might lead to plugin isolate errors
      try {
        tz.setLocalLocation(tz.UTC);
      } catch (_) {}
    }

    // Request permission for Android 13+ notifications
    // IMPORTANT: Only request permission in the main UI app, not in background isolate
    if (androidPlugin != null && !isBackground) {
      try {
        final status = await androidPlugin.requestNotificationsPermission();
        debugPrint(
          'NotificationService: Android notifications permission status: $status',
        );

        // For Android 14+, exact alarms need explicit permission or it will fallback to inexact
        final exactStatus = await androidPlugin.requestExactAlarmsPermission();
        debugPrint(
          'NotificationService: Android exact alarms permission status: $exactStatus',
        );
      } catch (e) {
        debugPrint('NotificationService: Failed to request permissions: $e');
      }
    }
  }

  Future<AndroidScheduleMode> _getScheduleMode() async {
    final androidPlugin = _notificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (androidPlugin == null) return AndroidScheduleMode.inexactAllowWhileIdle;

    final bool? canScheduleExact = await androidPlugin
        .canScheduleExactNotifications();
    return (canScheduleExact ?? false)
        ? AndroidScheduleMode.exactAllowWhileIdle
        : AndroidScheduleMode.inexactAllowWhileIdle;
  }

  Future<void> scheduleNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledTime,
    String? payload,
    bool showAction = true,
  }) async {
    try {
      final l10n = await _l10n;
      final scheduleMode = await _getScheduleMode();

      final List<AndroidNotificationAction>? actions = showAction
          ? [
              AndroidNotificationAction(
                'complete_infusion',
                l10n.actionDone,
                showsUserInterface: false,
                cancelNotification: true,
              ),
              AndroidNotificationAction(
                'skip_infusion',
                l10n.actionSkip,
                showsUserInterface: false,
                cancelNotification: true,
              ),
            ]
          : null;

      await _notificationsPlugin.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: tz.TZDateTime.from(scheduledTime, tz.local),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'med_reminders',
            l10n.channelMedReminders,
            importance: Importance.max,
            priority: Priority.high,
            visibility: NotificationVisibility.public,
            showWhen: true,
            enableVibration: true,
            fullScreenIntent: false,
            actions: actions,
            // Re-using the same ID updates the notification.
            // We use 'onlyAlertOnce: false' to ensure it makes sound again when replaced.
            onlyAlertOnce: false,
          ),
          iOS: DarwinNotificationDetails(
            categoryIdentifier: showAction ? treatmentReminderCategoryId : null,
          ),
          macOS: DarwinNotificationDetails(
            categoryIdentifier: showAction ? treatmentReminderCategoryId : null,
          ),
        ),
        androidScheduleMode: scheduleMode,
        payload: payload,
      );
    } catch (e) {
      debugPrint(
        'NotificationService: Failed to schedule notification $id: $e',
      );
    }
  }

  static void _onNotificationResponse(NotificationResponse response) {
    debugPrint('NotificationService: Notification tapped: ${response.payload}');
    if (response.payload != null) {
      final id = int.tryParse(response.payload!);
      if (id != null) {
        if (response.actionId == 'complete_infusion') {
          _handleCompleteInfusion(id);
        } else if (response.actionId == 'skip_infusion') {
          _handleSkipInfusion(id);
        }
      } else if (response.payload == 'open_backup_settings') {
        // This is handled in the UI usually, but we can log it
        debugPrint(
          'NotificationService: Backup settings requested via notification',
        );
      }
    }
  }

  static Future<void> _handleCompleteInfusion(int treatmentId) =>
      _runReminderAction(
        NotificationService()._notificationsPlugin,
        treatmentId,
        _logCompletedTreatment,
      );

  static Future<void> _handleSkipInfusion(int treatmentId) =>
      _runReminderAction(
        NotificationService()._notificationsPlugin,
        treatmentId,
        _skipTreatment,
      );

  /// Registers the reminders for [treatment]. They name [medication] and the
  /// dose: with two intakes due together, "Done" must not be a guess.
  Future<void> scheduleTreatmentReminders(
    PlannedInfusion treatment, {
    Medication? medication,
  }) async {
    final now = DateTime.now();
    final l10n = await _l10n;
    final name = medication == null
        ? l10n.reminderGenericMedication
        : '${medication.name} '
              '(${NumberFormat.decimalPattern(l10n.localeName).format(treatment.dosage)}'
              ' ${medication.unit})';

    final prefs = await SharedPreferences.getInstance();
    final quietStart = prefs.getInt('quiet_hours_start') ?? 22;
    final quietEnd = prefs.getInt('quiet_hours_end') ?? 6;

    bool isQuiet(DateTime time) {
      final hour = time.hour;
      if (quietStart > quietEnd) {
        return hour >= quietStart || hour < quietEnd;
      } else {
        return hour >= quietStart && hour < quietEnd;
      }
    }

    // Each follow-up gets its own ID in the per-treatment block [baseId, baseId+99].
    // Using the same ID would cause zonedSchedule to overwrite earlier alarms,
    // so only the last-scheduled reminder would ever fire.
    final int baseId = _getBaseId(treatment.id);

    // Always cancel the whole block first so a re-schedule cleans up stale entries.
    await cancelTreatmentReminders(treatment.id);

    // 1. Initial notification at the treatment time. Quiet hours do not apply:
    // the patient chose this time, and suppressing it here meant a 22:00 tablet
    // was never announced at all. Exactly midnight is the exception — that is
    // what schedules without an intake time are stored as.
    final hasIntakeTime =
        treatment.date.hour != 0 || treatment.date.minute != 0;
    if (treatment.date.isAfter(now) &&
        (hasIntakeTime || !isQuiet(treatment.date))) {
      await scheduleNotification(
        id: baseId,
        title: l10n.reminderDueTitle,
        body: l10n.reminderDueBody(name),
        scheduledTime: treatment.date,
        payload: treatment.id.toString(),
      );
    }

    final snoozeEnabled = prefs.getBool('reminder_snooze') ?? true;
    final hourlyEnabled = prefs.getBool('reminder_hourly') ?? true;
    final snoozeIntervalMin = prefs.getInt('reminder_snooze_interval') ?? 15;

    // 2. Snooze follow-ups (3 reminders at the configured interval) — distinct
    // IDs so they coexist. Default 15 min → 15/30/45 min after the treatment.
    if (snoozeEnabled) {
      for (int i = 1; i <= 3; i++) {
        final time = treatment.date.add(
          Duration(minutes: i * snoozeIntervalMin),
        );
        if (time.isAfter(now) && !isQuiet(time)) {
          await scheduleNotification(
            id: baseId + i,
            title: l10n.reminderSnoozeTitle,
            body: l10n.reminderSnoozeBody(name),
            scheduledTime: time,
            payload: treatment.id.toString(),
          );
        }
      }
    }

    // 3. Hourly follow-ups (+1h / +2h / +3h) — distinct IDs so they coexist.
    if (hourlyEnabled) {
      for (int i = 1; i <= 3; i++) {
        final time = treatment.date.add(Duration(hours: i));
        if (time.isAfter(now) && !isQuiet(time)) {
          await scheduleNotification(
            id: baseId + 10 + i,
            title: l10n.reminderHourlyTitle,
            body: l10n.reminderHourlyBody(name),
            scheduledTime: time,
            payload: treatment.id.toString(),
          );
        }
      }
    }
  }

  Future<void> cancelTreatmentReminders(int treatmentId) async {
    final baseId = _getBaseId(treatmentId);
    // Main slot + 3 snooze slots + 3 hourly slots.
    await _notificationsPlugin.cancel(id: baseId);
    for (int i = 1; i <= 3; i++) {
      await _notificationsPlugin.cancel(id: baseId + i);
      await _notificationsPlugin.cancel(id: baseId + 10 + i);
    }
  }

  /// Cancels all scheduled notifications.
  /// Note: This is a heavy operation but useful during full resync.
  Future<void> cancelAllNotifications() async {
    await _notificationsPlugin.cancelAll();
  }

  /// Number of currently pending (scheduled but not yet delivered) requests.
  /// Used to stay under iOS's undocumented ~64-pending-request ceiling,
  /// which Android has no equivalent of.
  Future<int> getPendingNotificationCount() async {
    final pending = await _notificationsPlugin.pendingNotificationRequests();
    return pending.length;
  }

  // Offsets within a treatment's reminder block [baseId, baseId+13]:
  // baseId (initial), +1..+3 (snooze), +11..+13 (hourly).
  static const Set<int> _treatmentReminderOffsets = {0, 1, 2, 3, 11, 12, 13};

  /// Cancels treatment-reminder alarms the app no longer wants delivered:
  /// orphans whose backing PlannedInfusion is gone (e.g. a discontinued or
  /// deleted medication) *and* reminders for intakes that have since been
  /// confirmed or skipped. [validTreatmentIds] are the ids of planned infusions
  /// that should keep their reminders — i.e. the still-open ones.
  ///
  /// This is the safety net for the completed case: it does not care *how* the
  /// pending alarms survived confirmation, so a device that already accumulated
  /// them self-heals on the next sweep.
  Future<void> cancelStaleTreatmentReminders(Set<int> validTreatmentIds) async {
    try {
      final pending = await _notificationsPlugin.pendingNotificationRequests();
      for (final req in pending) {
        final id = req.id;
        // reserved/system ids live below the treatment range
        if (id < 100) {
          continue;
        }
        final offset = id % 100;
        if (!_treatmentReminderOffsets.contains(offset)) continue;
        final treatmentId = id ~/ 100;
        if (!validTreatmentIds.contains(treatmentId)) {
          await _notificationsPlugin.cancel(id: id);
          debugPrint(
            'NotificationService: Cancelled stale reminder $id (treatment $treatmentId).',
          );
        }
      }
    } catch (e) {
      debugPrint('NotificationService: Failed to sweep stale reminders: $e');
    }
  }

  int _getBaseId(int treatmentId) {
    // Fixed ids (888, 5555, 6666, 7777, 8888, 9998, 9999) lie inside this range
    // but never collide: their last two digits are not in
    // [_treatmentReminderOffsets]. Keep it that way when adding one.
    return treatmentId * 100;
  }

  static const int _timerCompletionId = 9998;

  Future<void> scheduleTimerCompletionNotification(DateTime endTime) async {
    await cancelTimerCompletionNotification();
    try {
      final l10n = await _l10n;
      final scheduleMode = await _getScheduleMode();
      await _notificationsPlugin.zonedSchedule(
        id: _timerCompletionId,
        title: l10n.timerFinishedTitle,
        body: l10n.timerFinishedBody,
        // Use UTC explicitly: the background isolate sets tz.local = UTC,
        // so fromMillisecondsSinceEpoch with tz.UTC is always correct
        scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(
          tz.UTC,
          endTime.millisecondsSinceEpoch,
        ),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'premed_timer',
            l10n.timerTitle,
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: const DarwinNotificationDetails(),
        ),
        androidScheduleMode: scheduleMode,
      );
    } catch (e) {
      debugPrint(
        'NotificationService: Failed to schedule timer completion: $e',
      );
    }
  }

  /// Says now that the timer has run out, in place of the scheduled
  /// notification, which may or may not have fired in this very second.
  Future<void> showTimerFinished() async {
    await cancelPremedicationTimer();
    final l10n = await _l10n;
    await _notificationsPlugin.show(
      id: _timerCompletionId,
      title: l10n.timerFinishedTitle,
      body: l10n.timerFinishedBody,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'premed_timer',
          l10n.timerTitle,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: const DarwinNotificationDetails(),
      ),
    );
  }

  Future<void> cancelTimerCompletionNotification() async {
    await _notificationsPlugin.cancel(id: _timerCompletionId);
  }

  Future<void> cancelPremedicationTimer() async {
    // Only these two ids belong to the timer. Do not cancel ranges here: every
    // id from 1000 up can be a treatment reminder (treatment id * 100 + offset).
    await cancelTimerProgress();
    await cancelTimerCompletionNotification();
  }

  Future<void> showTimerProgress(int minutes, int seconds) async {
    final l10n = await _l10n;
    final title = l10n.timerTitle;
    final content = l10n.timerNotificationRemaining(
      '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}',
    );

    await _notificationsPlugin.show(
      id: 9999, // Specific ID for timer progress
      title: title,
      body: content,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'premed_timer',
          l10n.timerTitle,
          importance: Importance.high,
          priority: Priority.high,
          ongoing: true,
          showWhen: false,
          onlyAlertOnce: true,
        ),
        iOS: const DarwinNotificationDetails(),
      ),
    );
  }

  Future<void> cancelTimerProgress() async {
    await _notificationsPlugin.cancel(id: 9999);
  }

  static const String _missedSignatureKey = 'missed_treatments_signature';

  Future<void> showMissedTreatmentsNotification(List<String> items) async {
    const int missedId = 5555;
    if (items.isEmpty) {
      await cancelMissedTreatmentsNotification();
      return;
    }

    // Re-showing an identical summary is what made this banner feel like it
    // "keeps coming back": the list is recomputed on every resume, every
    // confirmation and every sync, and on iOS each show() of the same id
    // re-delivers a fresh alert with sound. Only re-alert when the set of open
    // intakes actually changed.
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload(); // another isolate may have updated it
    final signature = items.join('|');
    if (prefs.getString(_missedSignatureKey) == signature) {
      return;
    }

    final l10n = await _l10n;
    final summary = items.length == 1
        ? items.first
        : l10n.missedIntakesSummary(items.length);
    final body = items.join('\n');

    await _notificationsPlugin.show(
      id: missedId,
      title: l10n.channelMissedIntakes,
      body: summary,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'missed_treatments',
          l10n.channelMissedIntakes,
          channelDescription: l10n.channelMissedIntakesDesc,
          importance: Importance.high,
          priority: Priority.high,
          visibility: NotificationVisibility.public,
          styleInformation: BigTextStyleInformation(
            body,
            contentTitle: l10n.channelMissedIntakes,
            summaryText: l10n.missedIntakesOpenCount(items.length),
          ),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
        ),
        macOS: const DarwinNotificationDetails(),
      ),
    );

    await prefs.setString(_missedSignatureKey, signature);
  }

  Future<void> cancelMissedTreatmentsNotification() async {
    await _notificationsPlugin.cancel(id: 5555);
    // Forget the signature too, otherwise the next genuinely-missed intake with
    // the same summary text would be suppressed by the de-duplication above.
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_missedSignatureKey);
  }

  Future<void> showStockWarningNotification(List<String> lowItems) async {
    if (lowItems.isEmpty) return;

    final l10n = await _l10n;
    final itemsText = lowItems.join(", ");

    await _notificationsPlugin.show(
      id: 8888, // Constant ID for stock warning to overwrite previous ones
      title: l10n.dashboardOrderRecommended,
      body: l10n.dashboardLowStockNames(itemsText),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'stock_warnings',
          l10n.channelStockWarnings,
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: const BigTextStyleInformation(''),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
        ),
      ),
    );
  }

  Future<void> scheduleBackupReminder() async {
    const int backupReminderId = 7777;

    final l10n = await _l10n;
    // Schedule for 10:00 AM every day
    final now = tz.TZDateTime.now(tz.local);
    var scheduledDate = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      10,
      0,
    );
    if (scheduledDate.isBefore(now)) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }

    await _notificationsPlugin.zonedSchedule(
      id: backupReminderId,
      title: l10n.backupReminderTitle,
      body: l10n.backupReminderBody,
      scheduledDate: scheduledDate,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'backup_warnings',
          l10n.channelBackupWarnings,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: const DarwinNotificationDetails(),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.time,
      payload: 'open_backup_settings',
    );
    debugPrint(
      'NotificationService: Daily backup reminder scheduled for 10:00.',
    );
  }

  Future<void> cancelBackupReminder() async {
    await _notificationsPlugin.cancel(id: 7777);
  }

  Future<void> showBackupFailureNotification(String error) async {
    final l10n = await _l10n;
    await _notificationsPlugin.show(
      id: 6666, // Constant ID for backup failure
      title: l10n.backupFailedTitle,
      body: l10n.backupFailedBody(error),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'backup_failures',
          l10n.channelBackupFailures,
          importance: Importance.high,
          priority: Priority.high,
          color: Colors.red,
        ),
        iOS: const DarwinNotificationDetails(),
      ),
      payload: 'open_backup_settings',
    );
  }

  Future<void> cancelBackupFailureNotification() async {
    await _notificationsPlugin.cancel(id: 6666);
  }
}

@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) {
  debugPrint(
    'NotificationService: Background action triggered: ${response.actionId}',
  );
  if (response.payload != null) {
    final id = int.tryParse(response.payload!);
    if (id != null) {
      if (response.actionId == 'complete_infusion') {
        _handleCompleteInfusionInBackground(id);
      } else if (response.actionId == 'skip_infusion') {
        _handleSkipInfusionInBackground(id);
      }
    }
  }
}

/// Initializes a plugin instance inside the headless action isolate.
///
/// The settings must match the platform: `initialize` throws an [ArgumentError]
/// when the entry for the current platform is missing, and on iOS that
/// exception aborted the whole action handler before it could mark the intake
/// as done or cancel its follow-up reminders.
@pragma('vm:entry-point')
Future<void> _initBackgroundPlugin(
  FlutterLocalNotificationsPlugin plugin,
) async {
  const androidSettings = AndroidInitializationSettings('notification_icon');
  // No categories/permission requests here — the main isolate already
  // registered them; re-requesting from a headless engine is unnecessary.
  const darwinSettings = DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  );

  switch (defaultTargetPlatform) {
    case TargetPlatform.iOS:
      await plugin.initialize(
        settings: const InitializationSettings(iOS: darwinSettings),
      );
    case TargetPlatform.macOS:
      await plugin.initialize(
        settings: const InitializationSettings(macOS: darwinSettings),
      );
    default:
      await plugin.initialize(
        settings: const InitializationSettings(android: androidSettings),
      );
  }
}

@pragma('vm:entry-point')
Future<void> _cancelTreatmentBlock(
  FlutterLocalNotificationsPlugin plugin,
  int treatmentId,
) async {
  final baseId = treatmentId * 100;
  await plugin.cancel(id: baseId);
  for (int i = 1; i <= 3; i++) {
    await plugin.cancel(id: baseId + i);
    await plugin.cancel(id: baseId + 10 + i);
  }
}

@pragma('vm:entry-point')
Future<void> _handleSkipInfusionInBackground(int treatmentId) =>
    _runReminderActionInBackground(treatmentId, _skipTreatment);

typedef _ReminderAction =
    Future<void> Function(AppDatabase db, AppLocalizations l10n, int id);

Future<void> _runReminderActionInBackground(
  int treatmentId,
  _ReminderAction action,
) async {
  final plugin = FlutterLocalNotificationsPlugin();
  try {
    await _initBackgroundPlugin(plugin);
  } catch (e) {
    // Saving the intake matters more than the notifications around it.
    debugPrint('NotificationService: Background: init failed: $e');
  }
  await _runReminderAction(plugin, treatmentId, action);
}

/// Saves what the patient tapped on a reminder and only then cancels its
/// follow-ups. The tap has already closed the notification, so if saving fails
/// it is shown again with that message; the follow-ups stay registered.
Future<void> _runReminderAction(
  FlutterLocalNotificationsPlugin plugin,
  int treatmentId,
  _ReminderAction action,
) async {
  final AppDatabase db;
  try {
    db = AppDatabase();
    await action(db, await LocaleProvider.l10nForBackground(), treatmentId);
  } catch (e) {
    debugPrint('NotificationService: Saving intake $treatmentId failed: $e');
    try {
      await _showActionFailed(plugin, treatmentId);
    } catch (e) {
      debugPrint('NotificationService: Showing the failure failed: $e');
    }
    return;
  }
  try {
    await _cancelTreatmentBlock(plugin, treatmentId);
    // Refreshes the summary of missed intakes, which may still list this one.
    await SchedulerService(db).checkMissedTreatments();
  } catch (e) {
    debugPrint('NotificationService: Clearing $treatmentId failed: $e');
  }
}

Future<void> _showActionFailed(
  FlutterLocalNotificationsPlugin plugin,
  int treatmentId,
) async {
  final l10n = await LocaleProvider.l10nForBackground();
  await plugin.show(
    // The reminder's own id: confirming the intake in the app clears it.
    id: treatmentId * 100,
    title: l10n.reminderActionFailedTitle,
    body: l10n.reminderActionFailedBody,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        'med_reminders',
        l10n.channelMedReminders,
        importance: Importance.max,
        priority: Priority.high,
        styleInformation: const BigTextStyleInformation(''),
      ),
      iOS: const DarwinNotificationDetails(),
      macOS: const DarwinNotificationDetails(),
    ),
  );
}

Future<void> _skipTreatment(AppDatabase db, AppLocalizations l10n, int id) =>
    db.skipPlannedInfusion(id, l10n.notificationSkippedNote);

/// Marks [treatmentId] as done and records it the way the in-app flow does:
/// one infusion log plus the medication and supply stock deductions, all in
/// a single transaction.
///
/// This used to skip the log for any medication that tracks batch numbers,
/// weight or the timer — which is every medication by default — so tapping
/// "Done" on the reminder made the intake vanish from the dashboard with no
/// diary entry and no stock change. Batch number and weight can be added
/// afterwards by editing the diary entry. Already-completed intakes are left
/// alone so a stale notification cannot log the same infusion twice.
Future<void> _logCompletedTreatment(
  AppDatabase db,
  AppLocalizations l10n,
  int treatmentId,
) async {
  await db.transaction(() async {
    final treatment = await (db.select(
      db.plannedInfusions,
    )..where((t) => t.id.equals(treatmentId))).getSingleOrNull();
    if (treatment == null || treatment.isCompleted) return;
    final med = await (db.select(
      db.medications,
    )..where((t) => t.id.equals(treatment.medicationId))).getSingleOrNull();
    await db.completePlannedInfusion(treatmentId);
    // The medication may have been deleted since the reminder was scheduled;
    // the intake is still marked done so its follow-ups stop.
    if (med == null) return;

    await db.updateMedication(
      med.copyWith(stock: med.stock - treatment.dosage),
    );
    final accessories = await db.getAccessoriesForMedication(med.id);
    for (final link in accessories) {
      final acc = await (db.select(
        db.accessories,
      )..where((t) => t.id.equals(link.accessoryId))).getSingleOrNull();
      if (acc == null) continue;
      await db.updateAccessory(
        acc.copyWith(stock: acc.stock - link.defaultQuantity),
      );
    }
    await db.insertInfusionLog(
      InfusionLogCompanion.insert(
        date: treatment.date,
        medicationId: med.id,
        dosage: treatment.dosage,
        notes: Value(l10n.notificationCompletedNote),
      ),
    );
  });
}

@pragma('vm:entry-point')
Future<void> _handleCompleteInfusionInBackground(int treatmentId) =>
    _runReminderActionInBackground(treatmentId, _logCompletedTreatment);
