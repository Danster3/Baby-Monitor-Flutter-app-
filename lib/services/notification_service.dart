import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Manages local notifications for noise/cry alerts.
///
/// Call [init] once at app start, then call [showNoiseAlert] whenever
/// the viewer detects noise while the app is in the background.
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  static const _channelId = 'baby_monitor_alerts';
  static const _channelName = 'Baby Monitor Alerts';
  static const _channelDesc =
      'Notifications for noise and crying detection';

  Future<void> init() async {
    if (_initialized) return;

    const androidInit =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);

    await _plugin.initialize(initSettings);

    // Create the high-importance notification channel
    const channel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDesc,
      importance: Importance.high,
      playSound: true,
      enableVibration: true,
    );
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);

    _initialized = true;
    debugPrint('[Notifications] Initialized');
  }

  /// Show a noise alert notification.
  ///
  /// [isCrying] = true â†’ "Baby is crying!"
  /// [isCrying] = false â†’ "Baby is making noise"
  Future<void> showNoiseAlert({required bool isCrying}) async {
    if (!_initialized) await init();

    final title = isCrying ? '\u{1F6A8} Baby is crying!' : '\ud83d\udc76 Baby noise detected';
    final body = isCrying
        ? 'Your baby sounds upset \u2014 check the monitor.'
        : 'Some noise was detected on the baby monitor.';

    const androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDesc,
      importance: Importance.high,
      priority: Priority.high,
      ticker: 'Baby Monitor Alert',
    );
    const details = NotificationDetails(android: androidDetails);

    await _plugin.show(
      isCrying ? 1 : 2, // different IDs so both can show simultaneously
      title,
      body,
      details,
    );
  }

  /// Cancel all active notifications (e.g., when app comes to foreground).
  Future<void> cancelAll() async {
    if (!_initialized) return;
    await _plugin.cancelAll();
  }
}
