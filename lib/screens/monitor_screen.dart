import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../services/monitor_signaling.dart';
import '../services/settings_service.dart';
import '../services/webrtc_service.dart';

class MonitorScreen extends StatefulWidget {
  const MonitorScreen({super.key});

  @override
  State<MonitorScreen> createState() => _MonitorScreenState();
}

class _MonitorScreenState extends State<MonitorScreen> {
  late MonitorSignaling _signaling;
  late WebRTCService _webRTC;
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();

  SignalingState _signalingState = SignalingState.idle;
  RTCPeerConnectionState? _connectionState;
  bool _micEnabled = true;
  bool _videoEnabled = true;
  bool _streamStarted = false;
  String? _errorMessage;

  // New features
  double _audioLevel = 0;
  bool _noiseAlertActive = false;
  bool _nightMode = false;
  bool _batterySaver = false;
  Timer? _audioLevelTimer;
  bool _reconnecting = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    WakelockPlus.enable();
    _init();
  }

  Future<void> _init() async {
    await SettingsService.instance.init();
    final savedNight = SettingsService.instance.nightMode;
    if (mounted) setState(() => _nightMode = savedNight);
    if (savedNight) {
      ScreenBrightness().setScreenBrightness(1.0).catchError((_) {});
    }

    await _localRenderer.initialize();
    _signaling = MonitorSignaling(port: 8080);
    _webRTC = WebRTCService(signaling: _signaling, isMonitor: true);
    _setupCallbacks();

    try {
      await _signaling.start();
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.toString());
    }
  }

  void _setupCallbacks() {
    _signaling.onStateChanged = (state) async {
      if (!mounted) return;
      setState(() => _signalingState = state);
      if (state == SignalingState.connected) {
        await _webRTC.initialize();
        await _webRTC.createOffer();
      }
    };

    _webRTC.onLocalStream = (stream) {
      if (!mounted) return;
      setState(() {
        _localRenderer.srcObject = stream;
        _streamStarted = true;
      });
      _startAudioPolling();
    };

    _webRTC.onConnectionStateChange = (s) {
      if (!mounted) return;
      setState(() => _connectionState = s);
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _stopAudioPolling();
        _prepareForNextViewer();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        // 'disconnected' is transient during ICE negotiation â€” don't tear down
        // immediately. Wait 6 s; if still disconnected then reset.
        _stopAudioPolling();
        Future.delayed(const Duration(seconds: 6), () {
          if (!mounted) return;
          if (_connectionState ==
              RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
            _prepareForNextViewer();
          }
        });
      }
    };

    _signaling.onVideoToggleReceived = (enabled) {
      _webRTC.toggleVideo(enabled);
    };
  }

  /// Auto-reconnect: dispose old WebRTC, create a fresh one so the
  /// next viewer that connects gets a clean session.
  Future<void> _prepareForNextViewer() async {
    if (_reconnecting) return;
    _reconnecting = true;
    await _webRTC.dispose();
    _webRTC = WebRTCService(signaling: _signaling, isMonitor: true);
    _setupCallbacks();
    if (mounted) {
      setState(() {
        _streamStarted = false;
        _connectionState = null;
        _audioLevel = 0;
        _noiseAlertActive = false;
        _micEnabled = true;
        _videoEnabled = true;
      });
    }
    _reconnecting = false;
  }

  void _startAudioPolling() {
    _audioLevelTimer?.cancel();
    _audioLevelTimer =
        Timer.periodic(const Duration(milliseconds: 600), (_) async {
      final level = await _webRTC.getAudioLevel();
      if (!mounted) return;
      final threshold = SettingsService.instance.noiseThreshold;
      setState(() {
        _audioLevel = level;
        _noiseAlertActive = level > threshold;
      });
      // Forward level to viewer so it can display a bar and send notifications
      _signaling.sendNoiseLevel(level);
    });
  }

  void _stopAudioPolling() {
    _audioLevelTimer?.cancel();
    _audioLevelTimer = null;
    if (mounted) setState(() { _audioLevel = 0; _noiseAlertActive = false; });
  }

  Future<void> _toggleNightMode() async {
    final next = !_nightMode;
    setState(() => _nightMode = next);
    SettingsService.instance.nightMode = next;
    try {
      if (next) {
        await ScreenBrightness().setScreenBrightness(1.0);
      } else if (!_batterySaver) {
        await ScreenBrightness().resetScreenBrightness();
      }
    } catch (_) {}
  }

  Future<void> _toggleBatterySaver() async {
    final next = !_batterySaver;
    setState(() => _batterySaver = next);
    try {
      if (next) {
        await ScreenBrightness().setScreenBrightness(0.01);
      } else if (_nightMode) {
        await ScreenBrightness().setScreenBrightness(1.0);
      } else {
        await ScreenBrightness().resetScreenBrightness();
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _audioLevelTimer?.cancel();
    ScreenBrightness().resetScreenBrightness().catchError((_) {});
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _localRenderer.dispose();
    _webRTC.dispose();
    _signaling.dispose();
    super.dispose();
  }

  // â”€â”€â”€ Status helpers â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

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
        return _signalingState == SignalingState.waiting
            ? Colors.orangeAccent
            : Colors.grey;
    }
  }

  String get _statusText {
    switch (_connectionState) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return 'Streaming Live';
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        return 'Connecting\u2026';
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        return 'Failed \u2014 waiting for viewer';
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return 'Viewer left \u2014 waiting';
      default:
        switch (_signalingState) {
          case SignalingState.waiting:
            return 'Waiting for viewer\u2026';
          case SignalingState.connected:
            return 'Viewer connected';
          case SignalingState.error:
            return 'Error';
          default:
            return 'Starting\u2026';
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
          // Dark background â€” camera is streaming but NOT previewed on this phone
          if (_streamStarted)
            _buildStreamingActiveOverlay()
          else
            _buildWaitingOverlay(),

          // Noise alert: red border flash
          if (_noiseAlertActive)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.redAccent, width: 5),
                  ),
                ),
              ),
            ),

          // Top bar
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  _buildIconBtn(
                      Icons.arrow_back, () => Navigator.pop(context)),
                  const SizedBox(width: 12),
                  Expanded(child: _buildStatusBadge()),
                ],
              ),
            ),
          ),

          // Audio level bar (while streaming)
          if (_streamStarted)
            Positioned(
              bottom: 120,
              left: 24,
              right: 24,
              child: _buildAudioBar(),
            ),

          // Bottom controls (while streaming)
          if (_streamStarted)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.92),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _buildCtrlBtn(
                            icon: _micEnabled ? Icons.mic : Icons.mic_off,
                            label: _micEnabled ? 'Mic On' : 'Mic Off',
                            active: _micEnabled,
                            onTap: () {
                              setState(() => _micEnabled = !_micEnabled);
                              _webRTC.toggleMicrophone(_micEnabled);
                            },
                          ),
                          _buildCtrlBtn(
                            icon: _videoEnabled
                                ? Icons.videocam
                                : Icons.videocam_off,
                            label: _videoEnabled ? 'Cam On' : 'Cam Off',
                            active: _videoEnabled,
                            onTap: () {
                              setState(() => _videoEnabled = !_videoEnabled);
                              _webRTC.toggleVideo(_videoEnabled);
                            },
                          ),
                          _buildCtrlBtn(
                            icon: Icons.flip_camera_android,
                            label: 'Flip',
                            active: true,
                            onTap: () => _webRTC.toggleCamera(),
                          ),
                          _buildCtrlBtn(
                            icon: _nightMode
                                ? Icons.brightness_high
                                : Icons.brightness_2,
                            label: _nightMode ? 'Night On' : 'Night',
                            active: _nightMode,
                            onTap: _toggleNightMode,
                          ),
                          _buildCtrlBtn(
                            icon: _batterySaver
                                ? Icons.battery_saver
                                : Icons.battery_std,
                            label: _batterySaver ? 'Dim On' : 'Dim',
                            active: _batterySaver,
                            onTap: _toggleBatterySaver,
                          ),
                          _buildEndBtn(),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // Shown while streaming â€” camera is captured but not shown on this screen
  Widget _buildStreamingActiveOverlay() {
    return Container(
      color: const Color(0xFF0A0A12),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [Color(0xFF4D8EF5), Color(0xFF7FBDFF)]),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                      color: const Color(0xFF4D8EF5).withValues(alpha: 0.5),
                      blurRadius: 24),
                ],
              ),
              child: const Icon(Icons.videocam, size: 40, color: Colors.white),
            ),
            const SizedBox(height: 20),
            const Text(
              'Streaming to Viewer',
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Colors.white),
            ),
            const SizedBox(height: 6),
            const Text(
              'Camera preview hidden on this phone',
              style: TextStyle(color: Color(0xFF6B96C8), fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  // Audio level bar widget
  Widget _buildAudioBar() {
    final color = _noiseAlertActive
        ? Colors.redAccent
        : (_audioLevel > 0.05 ? Colors.orangeAccent : Colors.greenAccent);
    return Row(
      children: [
        Icon(Icons.mic, size: 12, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: _audioLevel.clamp(0.0, 1.0),
              backgroundColor: Colors.white12,
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 6,
            ),
          ),
        ),
        const SizedBox(width: 6),
        if (_noiseAlertActive)
          const Text('LOUD',
              style: TextStyle(
                  color: Colors.redAccent,
                  fontSize: 10,
                  fontWeight: FontWeight.bold)),
      ],
    );
  }

  // Waiting overlay â€” shown before viewer connects
  Widget _buildWaitingOverlay() {
    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline,
                  color: Colors.redAccent, size: 48),
              const SizedBox(height: 12),
              Text(
                _errorMessage!,
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final ip = _signaling.localIp;

    return Center(
      child: SingleChildScrollView(
        padding:
            const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                    colors: [Color(0xFF4D8EF5), Color(0xFF7FBDFF)]),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                      color: const Color(0xFF4D8EF5).withValues(alpha: 0.5),
                      blurRadius: 24),
                ],
              ),
              child: const Icon(Icons.baby_changing_station,
                  size: 40, color: Colors.white),
            ),
            const SizedBox(height: 24),
            const Text('Monitor Ready',
                style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
            const SizedBox(height: 6),
            const Text('Waiting for viewer to connect\u2026',
                style: TextStyle(color: Color(0xFF6B96C8), fontSize: 14)),
            const SizedBox(height: 20),

            // Night mode & battery saver toggles
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildToggleChip(
                  icon: Icons.brightness_2,
                  label: 'Night Mode',
                  active: _nightMode,
                  onTap: _toggleNightMode,
                ),
                const SizedBox(width: 12),
                _buildToggleChip(
                  icon: Icons.battery_saver,
                  label: 'Battery Saver',
                  active: _batterySaver,
                  onTap: _toggleBatterySaver,
                ),
              ],
            ),

            const SizedBox(height: 20),

            if (ip != null) ...[
              GestureDetector(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: ip));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: const Text('IP copied to clipboard'),
                    backgroundColor: const Color(0xFF4D8EF5),
                    behavior: SnackBarBehavior.floating,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    duration: const Duration(seconds: 2),
                  ));
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D1D35),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: const Color(0xFF4D8EF5).withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.wifi,
                          size: 16, color: Color(0xFF4D8EF5)),
                      const SizedBox(width: 8),
                      Text(
                        ip,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                          letterSpacing: 1,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Icon(Icons.copy,
                          size: 14, color: Color(0xFF6B96C8)),
                    ],
                  ),
                ),
              ),
            ] else ...[
              const CircularProgressIndicator(color: Color(0xFF4D8EF5)),
              const SizedBox(height: 12),
              const Text('Getting IP address\u2026',
                  style: TextStyle(color: Color(0xFF6B96C8))),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildToggleChip({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? const Color(0xFF4D8EF5).withValues(alpha: 0.25)
              : const Color(0xFF0D1D35),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active
                ? const Color(0xFF4D8EF5)
                : const Color(0xFF1B3456),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 14,
                color: active
                    ? const Color(0xFF4D8EF5)
                    : const Color(0xFF6B96C8)),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 12,
                    color: active
                        ? const Color(0xFF4D8EF5)
                        : const Color(0xFF6B96C8))),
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
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: active
                  ? Colors.white.withValues(alpha: 0.2)
                  : Colors.redAccent.withValues(alpha: 0.3),
              shape: BoxShape.circle,
              border: Border.all(
                color: active
                    ? Colors.white.withValues(alpha: 0.4)
                    : Colors.redAccent.withValues(alpha: 0.6),
              ),
            ),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
          const SizedBox(height: 4),
          Text(label,
              style:
                  const TextStyle(color: Colors.white70, fontSize: 9)),
        ],
      ),
    );
  }

  Widget _buildEndBtn() {
    return GestureDetector(
      onTap: () => Navigator.pop(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: const BoxDecoration(
                color: Colors.redAccent, shape: BoxShape.circle),
            child:
                const Icon(Icons.call_end, color: Colors.white, size: 24),
          ),
          const SizedBox(height: 4),
          const Text('End',
              style: TextStyle(color: Colors.white70, fontSize: 9)),
        ],
      ),
    );
  }
}
