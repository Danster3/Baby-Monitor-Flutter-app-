import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Entry-point called by the foreground task runner in its own isolate.
/// We don't need to do work here â€” the main isolate handles everything.
/// This just keeps the Android foreground service alive.
@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(_NoopTaskHandler());
}

class _NoopTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// Manages the foreground service that keeps the app alive while
/// the viewer is connected with the screen off.
class BackgroundService {
  BackgroundService._();
  static final BackgroundService instance = BackgroundService._();

  void init() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'baby_monitor_bg',
        channelName: 'Baby Monitor',
        channelDescription: 'Keeps the baby monitor listening in the background',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  Future<void> start() async {
    if (await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.startService(
      serviceId: 1001,
      notificationTitle: 'Baby Monitor',
      notificationText: 'Listening for your babyâ€¦',
      callback: startCallback,
    );
  }

  Future<void> stop() async {
    if (!await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.stopService();
  }

  Future<void> updateNotification(String text) async {
    await FlutterForegroundTask.updateService(
      notificationTitle: 'Baby Monitor',
      notificationText: text,
    );
  }

  /// Prompts Android to exempt the app from battery optimisation (Doze mode).
  /// Without this, Android can throttle or kill the foreground service on
  /// devices with aggressive power management (Samsung, Xiaomi, etc.).
  Future<void> requestBatteryExemption() async {
    await FlutterForegroundTask.requestIgnoreBatteryOptimization();
  }
}
