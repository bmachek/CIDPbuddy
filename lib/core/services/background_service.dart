import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../features/reminders/services/notification_service.dart';
import '../database/database.dart';
import 'scheduler_service.dart';
import 'medication_service.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cidpbuddy/core/l10n/locale_provider.dart';

@pragma('vm:entry-point')
class BackgroundService {
  /// Whether `flutter_background_service` has an implementation here. It
  /// ships Android and iOS only; on desktop, web and in widget tests even
  /// reading `FlutterBackgroundService()` throws, so every caller that is
  /// not itself platform-gated must check this first.
  static bool get isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static const String timerKey = 'timer_seconds_remaining';
  static const String timerRunningKey = 'timer_is_running';
  // Persisted across service restarts so the timer survives a force-kill
  static const String timerEndEpochKey = 'timer_end_epoch_ms';

  static Future<void> initialize() async {
    final service = FlutterBackgroundService();
    final l10n = await LocaleProvider.l10nForBackground();

    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onStart,
        autoStart: true,
        isForegroundMode:
            true, // We use true but the channel importance is MIN, so it's silent but protected
        notificationChannelId: 'background_service',
        initialNotificationTitle: 'CIDP Buddy',
        initialNotificationContent: l10n.backgroundServiceRunning,
        foregroundServiceNotificationId: 888,
      ),
      iosConfiguration: IosConfiguration(
        autoStart: true,
        onForeground: onStart,
        onBackground: onIosBackground,
      ),
    );
  }

  @pragma('vm:entry-point')
  static Future<bool> onIosBackground(ServiceInstance service) async {
    return true;
  }

  @pragma('vm:entry-point')
  static void onStart(ServiceInstance service) async {
    DartPluginRegistrant.ensureInitialized();

    final notifService = NotificationService();
    await notifService.init(isBackground: true);
    final l10n = await LocaleProvider.l10nForBackground();

    if (service is AndroidServiceInstance) {
      // Heals devices on which an earlier build stored background mode.
      // Not awaited: the plugin never answers if the switch fails, and the
      // rest of this isolate must start regardless.
      unawaited(service.setAsForegroundService());

      service.on('setAsForeground').listen((event) {
        service.setAsForegroundService();
      });
    }

    service.on('stopService').listen((event) {
      service.stopSelf();
    });

    // Timer logic
    Timer? timer;
    int secondsRemaining = 0;
    bool isRunning = false;
    // True from the moment a timer is started until it finishes or is reset.
    // Stays true while merely paused, so the UI can still offer a way back
    // into a half-finished timer after the modal was swiped away.
    bool sessionActive = false;
    final AudioPlayer audioPlayer = AudioPlayer();
    final prefs = await SharedPreferences.getInstance();

    /// [finished] is only sent once, at the moment the timer runs out: a sheet
    /// opened later starts with a fresh timer.
    void broadcastState({bool finished = false}) {
      service.invoke('timerUpdate', {
        'secondsRemaining': secondsRemaining,
        'isRunning': isRunning,
        'sessionActive': sessionActive,
        'finished': finished,
      });
    }

    /// Stops the countdown but keeps the session, i.e. pause.
    Future<void> pauseTimer() async {
      timer?.cancel();
      isRunning = false;
      await prefs.remove(timerEndEpochKey);
      await notifService.cancelPremedicationTimer();
      broadcastState();

      // The service stays in foreground mode. Leaving it is remembered across
      // restarts, and BootReceiver.kt always uses startForegroundService():
      // Android kills an app whose service then never enters the foreground.
      if (service is AndroidServiceInstance) {
        unawaited(
          service.setForegroundNotificationInfo(
            title: 'CIDP Buddy',
            content: l10n.backgroundServiceRunning,
          ),
        );
      }
    }

    /// Ends the session entirely (finished or explicitly reset).
    Future<void> endSession() async {
      sessionActive = false;
      await pauseTimer();
    }

    Future<void> startTimerWithSeconds(int seconds) async {
      if (service is AndroidServiceInstance) {
        await service.setAsForegroundService();
      }
      secondsRemaining = seconds;
      isRunning = true;
      sessionActive = true;
      timer?.cancel();

      // Persist the absolute end time so we can resume after a force-kill
      final endEpoch = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
      await prefs.setInt(timerEndEpochKey, endEpoch);

      // Schedule an exact-alarm notification that fires when the timer ends;
      // this fires even if the service cannot restart in time
      await notifService.scheduleTimerCompletionNotification(
        DateTime.fromMillisecondsSinceEpoch(endEpoch),
      );

      timer = Timer.periodic(const Duration(seconds: 1), (t) async {
        // Recompute from the persisted absolute end time rather than just
        // decrementing a counter. On iOS this Dart isolate is starved of CPU
        // time whenever the app is backgrounded (no true foreground service
        // like Android), so a plain decrement would sit frozen for the whole
        // background duration and only resume counting down once the app
        // returns — i.e. the timer would appear to "pause" instead of
        // reflecting the real elapsed time. Deriving from wall-clock time
        // self-corrects the instant this tick gets to run again.
        final previousRemaining = secondsRemaining;
        final storedEnd = prefs.getInt(timerEndEpochKey) ?? endEpoch;
        secondsRemaining =
            ((storedEnd - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();

        if (secondsRemaining > 0) {
          if (secondsRemaining ~/ 60 < previousRemaining ~/ 60) {
            // Minute signal (bell sound, 3 times)
            try {
              for (int i = 0; i < 3; i++) {
                await audioPlayer.play(AssetSource('audio/bell.mp3'));
                if (i < 2) {
                  await Future.delayed(const Duration(milliseconds: 1500));
                }
              }
            } catch (e) {
              debugPrint('Background Minute Signal Error: $e');
            }
          }

          // The bell takes three seconds. If the timer was paused or reset in
          // the meantime, showing the progress again would leave a stuck
          // notification behind.
          if (!isRunning || !t.isActive) return;

          broadcastState();

          if (service is AndroidServiceInstance) {
            final mins = secondsRemaining ~/ 60;
            final secs = secondsRemaining % 60;
            service.setForegroundNotificationInfo(
              title: l10n.timerTitle,
              content: l10n.timerNotificationRemaining(
                '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}',
              ),
            );
            await notifService.showTimerProgress(mins, secs);
          }
        } else {
          secondsRemaining = 0;
          await endSession();
          broadcastState(finished: true);
          // endSession cancelled the notification scheduled for this moment. It
          // has to be there for a patient who does not hear the ping.
          try {
            await notifService.showTimerFinished();
          } catch (e) {
            debugPrint('Background Timer Notification Error: $e');
          }
          try {
            await audioPlayer.play(AssetSource('audio/ping.mp3'));
          } catch (e) {
            debugPrint('Background Final Signal Error: $e');
          }
        }
      });
    }

    // Auto-resume a timer that was running before the service was force-killed
    final persistedEndEpoch = prefs.getInt(timerEndEpochKey);
    if (persistedEndEpoch != null) {
      final remaining =
          (persistedEndEpoch - DateTime.now().millisecondsSinceEpoch) ~/ 1000;
      if (remaining > 0) {
        await startTimerWithSeconds(remaining);
      } else {
        // Timer already expired while service was dead; clean up
        await prefs.remove(timerEndEpochKey);
        await notifService.cancelPremedicationTimer();
      }
    }

    service.on('startTimer').listen((event) async {
      final seconds = event?['seconds'] as int? ?? 15 * 60;
      await startTimerWithSeconds(seconds);
    });

    service.on('stopTimer').listen((event) async {
      await pauseTimer();
    });

    service.on('resetTimer').listen((event) async {
      secondsRemaining = event?['seconds'] as int? ?? 0;
      await endSession();
    });

    service.on('getTimerState').listen((event) {
      // Recompute here too rather than trusting `secondsRemaining`: on iOS
      // the periodic tick can be starved for the whole time the app was
      // backgrounded, so the closure variable may still reflect the moment
      // it was last able to run rather than the real elapsed time. The
      // modal calls this immediately on reopening, so it must not wait for
      // the next tick to self-correct.
      if (isRunning) {
        final storedEnd = prefs.getInt(timerEndEpochKey);
        if (storedEnd != null) {
          final computed =
              ((storedEnd - DateTime.now().millisecondsSinceEpoch) / 1000)
                  .ceil();
          secondsRemaining = computed < 0 ? 0 : computed;
        }
      }
      broadcastState();
    });

    // Periodic tasks (Schedule Sync)
    // Run sync every 24 hours or on start
    Timer.periodic(const Duration(hours: 24), (t) async {
      await _performSync();
    });

    // Also perform an initial sync after a short delay
    Future.delayed(const Duration(seconds: 10), () => _performSync());
  }

  static Future<void> _performSync() async {
    try {
      final db = AppDatabase();
      final scheduler = SchedulerService(db);
      await scheduler.syncPlannedInfusions();
      await scheduler.checkMissedTreatments();

      // Perform stock check
      final medService = MedicationService(db);
      final lowItems = await medService.getLowStockItemsSummary();
      if (lowItems.isNotEmpty) {
        await NotificationService().showStockWarningNotification(lowItems);
      }

      debugPrint('BackgroundService: Periodic sync and stock check completed.');
    } catch (e) {
      debugPrint('BackgroundService: Periodic sync failed: $e');
    }
  }
}
