import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../services/background_service.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import '../services/viewer_signaling.dart';
import '../services/webrtc_service.dart';

class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key});

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen>
    with WidgetsBindingObserver {
  final _ipController = TextEditingController();

  ViewerSignaling? _signaling;
  WebRTCService? _webRTC;
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();

  SignalingState _signalingState = SignalingState.idle;
  RTCPeerConnectionState? _connectionState;
  bool _hasRemoteStream = false;
  bool _connecting = false;
  bool _discovering = false;
  String? _errorMessage;
  MediaStream? _remoteStream;

  // Connection quality
  ConnectionStats _stats = const ConnectionStats();
  Timer? _statsTimer;

  // Auto-reconnect
  bool _autoReconnect = true;
  Timer? _reconnectTimer;
  Timer? _reconnectDebounceTimer;
  int _reconnectCountdown = 0;
  int _connectGen = 0; // incremented on every new connect attempt

  // Talk-back
  bool _talkbackActive = false;

  // PiP
  static const _pipChannel = MethodChannel('baby_monitor/pip');

  // Noise / video
  double _monitorNoiseLevel = 0.0;
  bool _videoEnabled = true;
  bool _audioMuted = true; // starts muted until noise crosses threshold
  DateTime? _lastNotificationTime;
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    WakelockPlus.enable();
    _remoteRenderer.initialize();
    _loadSettings();
    NotificationService.instance.init();
    BackgroundService.instance.init();
    // On Android 13+, POST_NOTIFICATIONS is a runtime permission. Without it
    // the foreground-service notification can't show and Android silently kills
    // the service. Request it alongside the battery-optimisation exemption.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Permission.notification.request();
      BackgroundService.instance.requestBatteryExemption();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      // Cancel alerts when user opens the app
      NotificationService.instance.cancelAll();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      // Ensure the foreground service is up whenever we leave the foreground,
      // even if connection hasn't fully completed yet.
      if (_signaling != null || _connecting) {
        BackgroundService.instance.start();
      }
    }
  }

  Future<void> _loadSettings() async {
    await SettingsService.instance.init();
    final lastIp = SettingsService.instance.lastIp;
    if (lastIp != null && lastIp.isNotEmpty && mounted) {
      setState(() => _ipController.text = lastIp);
      // Auto-connect using the last known IP
      _connect();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    WakelockPlus.disable();
    BackgroundService.instance.stop();
    _statsTimer?.cancel();
    _reconnectTimer?.cancel();
    _reconnectDebounceTimer?.cancel();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _ipController.dispose();
    _remoteRenderer.dispose();
    _webRTC?.dispose();
    _signaling?.dispose();
    super.dispose();
  }

  // â”€â”€â”€ Connect â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _connect() async {
    final ip = _ipController.text.trim();
    if (ip.isEmpty) {
      setState(() => _errorMessage = 'Enter the monitor phone\'s IP address');
      return;
    }

    _reconnectTimer?.cancel();
    _reconnectDebounceTimer?.cancel();
    final gen = ++_connectGen; // any callback from a previous attempt gets ignored

    setState(() {
      _connecting = true;
      _errorMessage = null;
      _hasRemoteStream = false;
      _remoteStream = null;
      _talkbackActive = false;
      _reconnectCountdown = 0;
      _connectionState = null;
      _monitorNoiseLevel = 0.0;
      _audioMuted = true;
    });

    // Start the foreground service NOW so Android can't kill the process
    // while the WebRTC handshake is in progress or if the user switches apps.
    BackgroundService.instance.start();

    _stopStatsPolling();

    // Silence old callbacks before tearing down so dispose doesn't re-trigger
    _signaling?.onStateChanged = null;
    _signaling?.onNoiseLevelReceived = null;
    _webRTC?.onConnectionStateChange = null;
    _webRTC?.onRemoteStream = null;
    final oldSignaling = _signaling;
    final oldWebRTC = _webRTC;
    _signaling = null;
    _webRTC = null;
    oldSignaling?.dispose();
    await oldWebRTC?.dispose(); // await so the old PC is fully closed first

    if (!mounted || gen != _connectGen) return;

    final signaling = ViewerSignaling();
    final webRTC = WebRTCService(signaling: signaling, isMonitor: false);

    signaling.onNoiseLevelReceived = (level) {
      if (!mounted || gen != _connectGen) return;
      setState(() => _monitorNoiseLevel = level);
      _handleNoiseLevel(level);
    };

    signaling.onStateChanged = (state) {
      if (!mounted || gen != _connectGen) return;
      setState(() => _signalingState = state);
      if (state == SignalingState.error) {
        // WS failed to connect
        setState(() => _connecting = false);
        _scheduleAutoReconnect();
      } else if (state == SignalingState.disconnected) {
        // WS dropped; only act if WebRTC never reached connected
        if (_connectionState == null ||
            _connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateConnecting) {
          setState(() => _connecting = false);
          _scheduleAutoReconnect();
        }
      }
    };

    webRTC.onRemoteStream = (stream) {
      if (!mounted || gen != _connectGen) return;
      // Start muted â€” _handleNoiseLevel will unmute when level > threshold
      stream.getAudioTracks().forEach((t) => t.enabled = false);
      setState(() {
        _remoteRenderer.srcObject = stream;
        _hasRemoteStream = true;
        _remoteStream = stream;
        _audioMuted = true;
      });
    };

    webRTC.onConnectionStateChange = (s) {
      if (!mounted || gen != _connectGen) return;
      setState(() => _connectionState = s);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _stopReconnectDebounce();
        setState(() => _connecting = false);
        _startStatsPolling();
        BackgroundService.instance.start();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _stopStatsPolling();
        setState(() => _connecting = false);
        // Do NOT stop the service here â€” auto-reconnect fires from background
        // and starting a foreground service from background fails on Android 12+.
        _scheduleAutoReconnect();
      } else if (s ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        // Transient â€” give 8 s to recover before reconnecting
        _stopStatsPolling();
        _startReconnectDebounce(gen);
      }
    };

    await webRTC.initialize();
    if (!mounted || gen != _connectGen) return;

    await signaling.connect(ip, port: 8080);
    if (!mounted || gen != _connectGen) return;

    // Connection attempt is in progress (offer/answer ongoing)
    // Store refs so dispose() and future reconnects can clean up
    SettingsService.instance.lastIp = ip;
    setState(() {
      _signaling = signaling;
      _webRTC = webRTC;
    });
  }

  Future<void> _autoDiscover() async {
    _reconnectTimer?.cancel();
    _reconnectDebounceTimer?.cancel();
    final gen = ++_connectGen;

    setState(() {
      _discovering = true;
      _errorMessage = null;
      _connecting = false;
      _reconnectCountdown = 0;
      _connectionState = null;
    });

    _signaling?.onStateChanged = null;
    _signaling?.onNoiseLevelReceived = null;
    _webRTC?.onConnectionStateChange = null;
    _webRTC?.onRemoteStream = null;
    final oldSignaling = _signaling;
    final oldWebRTC = _webRTC;
    _signaling = null;
    _webRTC = null;
    oldSignaling?.dispose();
    await oldWebRTC?.dispose();

    if (!mounted || gen != _connectGen) return;

    final signaling = ViewerSignaling();
    final webRTC = WebRTCService(signaling: signaling, isMonitor: false);

    signaling.onNoiseLevelReceived = (level) {
      if (!mounted || gen != _connectGen) return;
      setState(() => _monitorNoiseLevel = level);
      _handleNoiseLevel(level);
    };

    signaling.onStateChanged = (state) {
      if (!mounted || gen != _connectGen) return;
      setState(() => _signalingState = state);
      if (state == SignalingState.error) {
        setState(() {
          _discovering = false;
          _errorMessage =
              'Monitor not found \u2014 make sure it is open on the same WiFi';
        });
      } else if (state == SignalingState.disconnected) {
        setState(() => _discovering = false);
        if (_connectionState == null ||
            _connectionState ==
                RTCPeerConnectionState.RTCPeerConnectionStateConnecting) {
          _scheduleAutoReconnect();
        }
      }
    };

    webRTC.onRemoteStream = (stream) {
      if (!mounted || gen != _connectGen) return;
      // Start muted â€” _handleNoiseLevel will unmute when level > threshold
      stream.getAudioTracks().forEach((t) => t.enabled = false);
      setState(() {
        _remoteRenderer.srcObject = stream;
        _hasRemoteStream = true;
        _remoteStream = stream;
        _audioMuted = true;
      });
    };

    webRTC.onConnectionStateChange = (s) {
      if (!mounted || gen != _connectGen) return;
      setState(() => _connectionState = s);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _stopReconnectDebounce();
        _startStatsPolling();
        BackgroundService.instance.start();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _stopStatsPolling();
        // Do NOT stop the service here â€” keep it running for auto-reconnect.
        _scheduleAutoReconnect();
      } else if (s ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _stopStatsPolling();
        _startReconnectDebounce(gen);
      }
    };

    await webRTC.initialize();
    if (!mounted || gen != _connectGen) return;

    await signaling.discover(
      onSearching: () {
        if (!mounted || gen != _connectGen) return;
        setState(() => _discovering = true);
      },
      onFound: (ip) {
        if (!mounted || gen != _connectGen) return;
        setState(() {
          _ipController.text = ip;
          SettingsService.instance.lastIp = ip;
        });
      },
    );

    if (!mounted || gen != _connectGen) return;
    setState(() {
      _signaling = signaling;
      _webRTC = webRTC;
      _discovering = false;
    });
  }

  // â”€â”€â”€ Stats polling â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  void _startStatsPolling() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_webRTC == null) return;
      final s = await _webRTC!.getConnectionStats();
      if (mounted) setState(() => _stats = s);
    });
  }

  void _stopStatsPolling() {
    _statsTimer?.cancel();
    _statsTimer = null;
    if (mounted) setState(() => _stats = const ConnectionStats());
  }

  // â”€â”€â”€ Auto-reconnect â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  /// Starts a grace-period (8 s) after a transient disconnect.
  /// If the peer recovers (goes back to connected), the debounce is cancelled.
  /// If it doesn't, we schedule a full reconnect.
  void _startReconnectDebounce(int gen) {
    _reconnectDebounceTimer?.cancel();
    _reconnectDebounceTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted || gen != _connectGen) return;
      _scheduleAutoReconnect();
    });
  }

  void _stopReconnectDebounce() {
    _reconnectDebounceTimer?.cancel();
    _reconnectDebounceTimer = null;
  }

  void _scheduleAutoReconnect() {
    if (_reconnectCountdown > 0) return; // already scheduled
    _stopReconnectDebounce();
    _reconnectTimer?.cancel();
    if (!_autoReconnect) {
      if (mounted) {
        setState(() => _errorMessage =
            'Disconnected \u2014 tap Connect to retry');
      }
      return;
    }
    setState(() => _reconnectCountdown = 5);
    _reconnectTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      if (_reconnectCountdown > 1) {
        setState(() => _reconnectCountdown--);
      } else {
        t.cancel();
        setState(() => _reconnectCountdown = 0);
        _connect();
      }
    });
  }

  // â”€â”€â”€ PiP â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _enterPiP() async {
    try {
      await _pipChannel.invokeMethod<bool>('enterPip');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Picture-in-Picture not available: $e'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ));
      }
    }
  }

  // â”€â”€â”€ Talk-back â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _toggleTalkback() async {
    if (_talkbackActive) {
      await _webRTC?.stopTalkback();
      setState(() => _talkbackActive = false);
    } else {
      await _webRTC?.startTalkback();
      setState(() => _talkbackActive = true);
    }
  }

  // â”€â”€â”€ Status â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  // â”€â”€â”€ Noise / Video toggle â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  /// Called each time the monitor sends a noise level update.
  void _handleNoiseLevel(double level) {
    final noise = SettingsService.instance.noiseThreshold;
    final cry = SettingsService.instance.cryThreshold;

    // â”€â”€ Audio gating â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
    // Unmute audio when noise crosses the threshold; mute again when quiet.
    final shouldMute = level < noise;
    if (shouldMute != _audioMuted) {
      _remoteStream?.getAudioTracks().forEach((t) => t.enabled = !shouldMute);
      if (mounted) setState(() => _audioMuted = shouldMute);
    }

    // â”€â”€ Notifications â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
    // Throttle to at most one notification per 30 s to avoid spam.
    final now = DateTime.now();
    final cooldownOk = _lastNotificationTime == null ||
        now.difference(_lastNotificationTime!).inSeconds >= 30;

    if (level >= cry) {
      BackgroundService.instance.updateNotification('ðŸš¨ Baby is crying!');
      if (_lifecycleState != AppLifecycleState.resumed) {
        // Background â€” send local notification
        if (cooldownOk) {
          _lastNotificationTime = now;
          NotificationService.instance.showNoiseAlert(isCrying: true);
        }
      } else {
        // Foreground â€” show a non-intrusive banner
        if (cooldownOk && mounted) {
          _lastNotificationTime = now;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      color: Colors.white, size: 18),
                  SizedBox(width: 8),
                  Text('Baby is crying!',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ],
              ),
              backgroundColor: Colors.redAccent,
              duration: const Duration(seconds: 4),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
          );
        }
      }
    } else if (level >= noise) {
      BackgroundService.instance.updateNotification('ðŸ‘¶ Noise detectedâ€¦');
      // Above noise threshold but not crying â€” background notification only
      if (_lifecycleState != AppLifecycleState.resumed && cooldownOk) {
        _lastNotificationTime = now;
        NotificationService.instance.showNoiseAlert(isCrying: false);
      }
    } else {
      // Quiet â€” reset foreground service notification
      BackgroundService.instance.updateNotification('Listening for your babyâ€¦');
    }
  }

  void _toggleVideoEnabled() {
    final next = !_videoEnabled;
    setState(() => _videoEnabled = next);
    _signaling?.sendVideoToggle(next);
  }

  void _showThresholdSettings() {
    double noiseTh = SettingsService.instance.noiseThreshold;
    double cryTh = SettingsService.instance.cryThreshold;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0D1D35),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40, height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text('Noise Thresholds',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  const Text(
                    'Set how loud the baby needs to be before you get a notification.',
                    style: TextStyle(color: Color(0xFF6B96C8), fontSize: 13),
                  ),
                  const SizedBox(height: 20),
                  _thresholdRow(
                    label: 'Any noise',
                    icon: Icons.volume_up,
                    color: Colors.orangeAccent,
                    value: noiseTh,
                    onChanged: (v) {
                      setSheetState(() => noiseTh = v);
                      SettingsService.instance.noiseThreshold = v;
                    },
                  ),
                  const SizedBox(height: 16),
                  _thresholdRow(
                    label: 'Crying',
                    icon: Icons.warning_amber_rounded,
                    color: Colors.redAccent,
                    value: cryTh,
                    onChanged: (v) {
                      setSheetState(() => cryTh = v);
                      SettingsService.instance.cryThreshold = v;
                    },
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Lower = more sensitive. Crying threshold should be higher than noise threshold.',
                    style: TextStyle(color: Color(0xFF3A5E8C), fontSize: 11),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _thresholdRow({
    required String label,
    required IconData icon,
    required Color color,
    required double value,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(color: color, fontWeight: FontWeight.w600)),
            const Spacer(),
            Text('${(value * 100).round()}%',
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ],
        ),
        SliderTheme(
          data: SliderThemeData(
            activeTrackColor: color,
            thumbColor: color,
            inactiveTrackColor: color.withValues(alpha: 0.25),
            overlayColor: color.withValues(alpha: 0.15),
          ),
          child: Slider(
            value: value,
            min: 0.01,
            max: 1.0,
            divisions: 99,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  // â”€â”€â”€ Status â”€â”€ (original section continues)

  Color get _statusColor {
    switch (_connectionState) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return Colors.greenAccent;
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        return Colors.orangeAccent;
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return Colors.redAccent;
      default:
        switch (_signalingState) {
          case SignalingState.connected:
            return Colors.orangeAccent;
          case SignalingState.error:
            return Colors.redAccent;
          default:
            return Colors.grey;
        }
    }
  }

  String get _statusText {
    if (_reconnectCountdown > 0) {
      return 'Reconnecting in ${_reconnectCountdown}s\u2026';
    }
    switch (_connectionState) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return 'Live';
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        return 'Connecting\u2026';
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        return 'Failed';
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return 'Disconnected';
      default:
        switch (_signalingState) {
          case SignalingState.connected:
            return 'Waiting for stream\u2026';
          case SignalingState.error:
            return 'Error';
          default:
            return 'Not connected';
        }
    }
  }

  // â”€â”€â”€ Build â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // Remote video (hidden if viewer toggled video off)
          if (_hasRemoteStream && _videoEnabled)
            RTCVideoView(
              _remoteRenderer,
              objectFit:
                  RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
            )
          else if (_hasRemoteStream && !_videoEnabled)
            Container(
              color: Colors.black,
              child: const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.videocam_off, color: Colors.white38, size: 52),
                    SizedBox(height: 12),
                    Text('Video paused',
                        style: TextStyle(color: Colors.white38, fontSize: 16)),
                  ],
                ),
              ),
            )
          else
            _buildConnectPanel(),

          // Top bar
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  _buildIconBtn(
                      Icons.arrow_back, () => Navigator.pop(context)),
                  const SizedBox(width: 12),
                  if (_hasRemoteStream ||
                      _signalingState != SignalingState.idle)
                    Expanded(child: _buildStatusBadge()),
                  const Spacer(),
                  // Threshold settings (only when streaming)
                  if (_hasRemoteStream) ...[
                    _buildIconBtn(Icons.tune, _showThresholdSettings),
                    const SizedBox(width: 8),
                  ],
                  // PiP button (only when streaming)
                  if (_hasRemoteStream)
                    _buildIconBtn(Icons.picture_in_picture_alt, _enterPiP),
                ],
              ),
            ),
          ),

          // Stats overlay (top-right, when connected)
          if (_connectionState ==
              RTCPeerConnectionState.RTCPeerConnectionStateConnected)
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.only(top: 60, right: 16),
                  child: _buildStatsOverlay(),
                ),
              ),
            ),

          // Bottom controls (when streaming)
          if (_hasRemoteStream)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 24, vertical: 16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.9),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Noise level bar
                      _buildNoiseLevelBar(),
                      const SizedBox(height: 10),
                      Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // Video toggle
                      _buildCtrlBtn(
                        icon: _videoEnabled
                            ? Icons.videocam
                            : Icons.videocam_off,
                        label: _videoEnabled ? 'Video On' : 'Video Off',
                        active: _videoEnabled,
                        color: Colors.cyanAccent,
                        onTap: _toggleVideoEnabled,
                      ),
                      // Auto-reconnect toggle
                      _buildCtrlBtn(
                        icon: _autoReconnect
                            ? Icons.autorenew
                            : Icons.sync_disabled,
                        label: _autoReconnect ? 'Auto On' : 'Auto Off',
                        active: _autoReconnect,
                        color: Colors.blueAccent,
                        onTap: () => setState(
                            () => _autoReconnect = !_autoReconnect),
                      ),
                      // Talk-back push-to-talk
                      _buildCtrlBtn(
                        icon: _talkbackActive
                            ? Icons.record_voice_over
                            : Icons.voice_over_off,
                        label: _talkbackActive ? 'Talk On' : 'Talk',
                        active: _talkbackActive,
                        color: Colors.greenAccent,
                        onTap: _toggleTalkback,
                      ),
                      // Disconnect
                      _buildEndBtn(),
                    ],
                  ),
                    ],
                  ),
                ),
              ),
            ),

          // Reconnect countdown overlay
          if (_reconnectCountdown > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.55),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 32, vertical: 20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0D1D35),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                            color: Colors.orangeAccent.withValues(alpha: 0.5)),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.autorenew,
                              color: Colors.orangeAccent, size: 40),
                          const SizedBox(height: 12),
                          Text(
                            'Reconnecting in $_reconnectCountdown s',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildNoiseLevelBar() {
    final noise = SettingsService.instance.noiseThreshold;
    final cry = SettingsService.instance.cryThreshold;
    final level = _monitorNoiseLevel.clamp(0.0, 1.0);
    final isCrying = level >= cry;
    final isNoisy = level >= noise;
    final barColor = isCrying
        ? Colors.redAccent
        : isNoisy
            ? Colors.orangeAccent
            : Colors.greenAccent;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              isCrying
                  ? Icons.warning_amber_rounded
                  : isNoisy
                      ? Icons.volume_up
                      : Icons.volume_off,
              size: 14,
              color: barColor,
            ),
            const SizedBox(width: 6),
            Text(
              isCrying
                  ? 'Crying detected!'
                  : isNoisy
                      ? 'Noise detected'
                      : 'Quiet',
              style: TextStyle(
                  color: barColor, fontSize: 11, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            // Audio gate indicator
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _audioMuted ? Icons.headset_off : Icons.headset,
                  size: 13,
                  color: _audioMuted ? Colors.white30 : Colors.cyanAccent,
                ),
                const SizedBox(width: 3),
                Text(
                  _audioMuted ? 'Audio off' : 'Audio on',
                  style: TextStyle(
                      color:
                          _audioMuted ? Colors.white30 : Colors.cyanAccent,
                      fontSize: 10),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 4),
        Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: level,
                backgroundColor: Colors.white12,
                valueColor: AlwaysStoppedAnimation<Color>(barColor),
                minHeight: 6,
              ),
            ),
            // Threshold markers
            Positioned.fill(
              child: LayoutBuilder(
                builder: (_, constraints) {
                  return Stack(
                    children: [
                      // Noise threshold tick
                      Positioned(
                        left: constraints.maxWidth * noise - 1,
                        top: 0,
                        bottom: 0,
                        child: Container(width: 2, color: Colors.orangeAccent.withValues(alpha: 0.8)),
                      ),
                      // Cry threshold tick
                      Positioned(
                        left: constraints.maxWidth * cry - 1,
                        top: 0,
                        bottom: 0,
                        child: Container(width: 2, color: Colors.redAccent.withValues(alpha: 0.8)),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStatsOverlay() {
    final color = _stats.qualityColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.signal_cellular_alt, size: 11, color: color),
              const SizedBox(width: 4),
              Text(_stats.bitrateLabel,
                  style: TextStyle(
                      color: color,
                      fontSize: 10,
                      fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.timer_outlined, size: 11, color: color),
              const SizedBox(width: 4),
              Text(_stats.rttLabel,
                  style: TextStyle(
                      color: color,
                      fontSize: 10,
                      fontWeight: FontWeight.w600)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildConnectPanel() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Icon
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [Color(0xFF0088FF), Color(0xFF00C8FF)]),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                      color: const Color(0xFF0088FF).withValues(alpha: 0.4),
                      blurRadius: 24),
                ],
              ),
              child: const Icon(Icons.personal_video_rounded,
                  size: 40, color: Colors.white),
            ),
            const SizedBox(height: 24),
            const Text('Viewer',
                style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
            const SizedBox(height: 6),
            const Text(
              'Auto-discover the monitor on your WiFi,\nor enter its IP manually',
              style: TextStyle(color: Color(0xFF6B96C8), fontSize: 14),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),

            // Auto-discover
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed:
                    (_connecting || _discovering) ? null : _autoDiscover,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00AA66),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(double.infinity, 54),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: _discovering
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2))
                    : const Icon(Icons.radar),
                label: Text(_discovering
                    ? 'Searching for monitor\u2026'
                    : 'Auto-Discover Monitor'),
              ),
            ),

            const SizedBox(height: 20),
            Row(children: [
              const Expanded(child: Divider(color: Color(0xFF1B3456))),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Text('or enter manually',
                    style: TextStyle(
                        color: Color(0xFF3A5E8C), fontSize: 12)),
              ),
              const Expanded(child: Divider(color: Color(0xFF1B3456))),
            ]),
            const SizedBox(height: 20),

            // IP input
            TextField(
              controller: _ipController,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
                letterSpacing: 1,
              ),
              decoration: InputDecoration(
                labelText: 'Monitor IP Address',
                hintText: '192.168.1.105',
                prefixIcon:
                    const Icon(Icons.wifi, color: Color(0xFF0088FF)),
                errorText: _errorMessage,
                errorStyle: const TextStyle(color: Colors.redAccent),
              ),
              onSubmitted: (_) => _connect(),
            ),
            const SizedBox(height: 8),
            const Text(
              'Port 8080 is used automatically.\nBoth phones must be on the same WiFi.',
              style: TextStyle(
                  color: Color(0xFF3A5E8C), fontSize: 12, height: 1.5),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),

            // Connect button
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _connecting ? null : _connect,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0088FF),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(double.infinity, 54),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: _connecting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2))
                    : const Icon(Icons.play_circle_outline),
                label: Text(_connecting ? 'Connecting\u2026' : 'Connect'),
              ),
            ),

            const SizedBox(height: 32),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0D1D35),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF1B3456)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lightbulb_outline,
                      size: 16, color: Color(0xFF0088FF)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'On the Monitor phone, the IP address is shown on screen. '
                      'Tap it to copy, then paste it here.',
                      style: TextStyle(
                          color: Color(0xFF6B96C8),
                          fontSize: 12,
                          height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _statusColor.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _statusColor,
              boxShadow: [BoxShadow(color: _statusColor, blurRadius: 6)],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            _statusText,
            style: TextStyle(
                color: _statusColor,
                fontSize: 12,
                fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildIconBtn(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.5),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }

  Widget _buildCtrlBtn({
    required IconData icon,
    required String label,
    required bool active,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: active
                  ? color.withValues(alpha: 0.3)
                  : Colors.white.withValues(alpha: 0.1),
              shape: BoxShape.circle,
              border: Border.all(
                color: active
                    ? color.withValues(alpha: 0.8)
                    : Colors.white.withValues(alpha: 0.3),
              ),
            ),
            child: Icon(icon,
                color: active ? color : Colors.white60, size: 26),
          ),
          const SizedBox(height: 4),
          Text(label,
              style:
                  const TextStyle(color: Colors.white70, fontSize: 10)),
        ],
      ),
    );
  }

  Widget _buildEndBtn() {
    return GestureDetector(
      onTap: () {
        _webRTC?.dispose();
        _signaling?.dispose();
        Navigator.pop(context);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: const BoxDecoration(
                color: Colors.redAccent, shape: BoxShape.circle),
            child: const Icon(Icons.call_end,
                color: Colors.white, size: 26),
          ),
          const SizedBox(height: 4),
          const Text('End',
              style: TextStyle(color: Colors.white70, fontSize: 10)),
        ],
      ),
    );
  }
}
