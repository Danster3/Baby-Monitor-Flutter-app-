import os

base = r'c:\Users\DanielForbes\Flutter_test_app\baby_monitor'

# ── Fix monitor_screen.dart: correct ScreenBrightness API ────────────────────
monitor_path = os.path.join(base, 'lib', 'screens', 'monitor_screen.dart')
with open(monitor_path, 'r', encoding='utf-8') as f:
    monitor = f.read()

monitor = monitor.replace(
    "ScreenBrightness.setApplicationScreenBrightness(1.0).catchError((_) {});",
    "ScreenBrightness().setScreenBrightness(1.0).catchError((_) {});"
)
monitor = monitor.replace(
    "ScreenBrightness.resetApplicationScreenBrightness().catchError((_) {});",
    "ScreenBrightness().resetScreenBrightness().catchError((_) {});"
)
monitor = monitor.replace(
    "await ScreenBrightness.setApplicationScreenBrightness(1.0);",
    "await ScreenBrightness().setScreenBrightness(1.0);"
)
monitor = monitor.replace(
    "await ScreenBrightness.resetApplicationScreenBrightness();",
    "await ScreenBrightness().resetScreenBrightness();"
)
monitor = monitor.replace(
    "await ScreenBrightness.setApplicationScreenBrightness(0.01);",
    "await ScreenBrightness().setScreenBrightness(0.01);"
)

with open(monitor_path, 'w', encoding='utf-8') as f:
    f.write(monitor)
print("monitor_screen.dart fixed")

# ── Fix webrtc_service.dart: correct MediaRecorder.start API ─────────────────
svc_path = os.path.join(base, 'lib', 'services', 'webrtc_service.dart')
with open(svc_path, 'r', encoding='utf-8') as f:
    svc = f.read()

# Replace startRecording signature and body
old_rec = '''  // Recording (Viewer records monitor stream)
  Future<bool> startRecording(MediaStream stream, String filePath) async {
    if (_isRecording) return false;
    try {
      _mediaRecorder = MediaRecorder();
      await _mediaRecorder!.start(
        stream,
        audioChannel: RecorderAudioChannel.OUTPUT,
        rotation: 0,
        filePath: filePath,
      );
      _isRecording = true;
      return true;
    } catch (e) {
      debugPrint('Recording start failed: $e');
      return false;
    }
  }'''

new_rec = '''  // Recording (Viewer records monitor stream)
  // [stream] is the remote stream; its first video track is recorded.
  Future<bool> startRecording(MediaStream stream, String filePath) async {
    if (_isRecording) return false;
    try {
      final videoTracks = stream.getVideoTracks();
      final videoTrack = videoTracks.isNotEmpty ? videoTracks.first : null;
      _mediaRecorder = MediaRecorder();
      await _mediaRecorder!.start(
        filePath,
        videoTrack: videoTrack,
        audioChannel: RecorderAudioChannel.INPUT,
      );
      _isRecording = true;
      return true;
    } catch (e) {
      debugPrint('Recording start failed: $e');
      return false;
    }
  }'''

svc = svc.replace(old_rec, new_rec)
with open(svc_path, 'w', encoding='utf-8') as f:
    f.write(svc)
print("webrtc_service.dart fixed")
