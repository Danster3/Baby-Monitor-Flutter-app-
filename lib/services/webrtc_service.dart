import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'signaling_base.dart';

/// Snapshot of WebRTC connection quality metrics.
class ConnectionStats {
  final double bitrateKbps;
  final double rttMs;
  final double packetLossPercent;

  const ConnectionStats({
    this.bitrateKbps = 0,
    this.rttMs = 0,
    this.packetLossPercent = 0,
  });

  String get bitrateLabel {
    if (bitrateKbps <= 0) return '\u2013';
    if (bitrateKbps >= 1000) {
      return '${(bitrateKbps / 1000).toStringAsFixed(1)} Mbps';
    }
    return '${bitrateKbps.round()} kbps';
  }

  String get rttLabel => rttMs <= 0 ? '\u2013' : '${rttMs.round()} ms';

  Color get qualityColor {
    if (bitrateKbps <= 0 && rttMs <= 0) return Colors.grey;
    if (rttMs > 300 || (bitrateKbps > 0 && bitrateKbps < 100)) {
      return Colors.redAccent;
    }
    if (rttMs > 150 || (bitrateKbps > 0 && bitrateKbps < 300)) {
      return Colors.orangeAccent;
    }
    return Colors.greenAccent;
  }
}

class WebRTCService {
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _talkbackStream;
  final SignalingBase _signaling;
  final bool isMonitor;

  int _lastBytes = 0;
  DateTime? _lastStatsTime;

  Function(MediaStream)? onLocalStream;
  Function(MediaStream)? onRemoteStream;
  Function(RTCPeerConnectionState)? onConnectionStateChange;

  static const Map<String, dynamic> _iceServers = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
    ],
  };

  static const Map<String, dynamic> _sdpConstraints = {
    'mandatory': {'OfferToReceiveAudio': true, 'OfferToReceiveVideo': true},
    'optional': [],
  };

  WebRTCService({required SignalingBase signaling, required this.isMonitor})
      : _signaling = signaling;

  Future<void> initialize() async {
    _signaling.onOfferReceived = _handleOffer;
    _signaling.onAnswerReceived = _handleAnswer;
    _signaling.onIceCandidateReceived = _handleIceCandidate;
    await _createPeerConnection();
    if (isMonitor) await _startLocalStream();
  }

  Future<void> _createPeerConnection() async {
    _peerConnection = await createPeerConnection(_iceServers);

    _peerConnection!.onIceCandidate = (candidate) {
      _signaling.sendIceCandidate(candidate);
    };

    _peerConnection!.onConnectionState = (state) {
      debugPrint('WebRTC state: $state');
      onConnectionStateChange?.call(state);
    };

    _peerConnection!.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        onRemoteStream?.call(event.streams[0]);
      }
    };

    _peerConnection!.onRenegotiationNeeded = () async {
      if (!isMonitor) {
        try {
          final offer = await _peerConnection!.createOffer(_sdpConstraints);
          await _peerConnection!.setLocalDescription(offer);
          _signaling.sendOffer(offer);
        } catch (e) {
          debugPrint('Renegotiation error: $e');
        }
      }
    };
  }

  Future<void> _startLocalStream() async {
    final constraints = {
      'audio': {
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
      },
      'video': {
        'facingMode': 'environment',
        'width': {'ideal': 1280},
        'height': {'ideal': 720},
        'frameRate': {'ideal': 30},
      },
    };
    try {
      _localStream = await navigator.mediaDevices.getUserMedia(constraints);
      onLocalStream?.call(_localStream!);
      for (final track in _localStream!.getTracks()) {
        await _peerConnection!.addTrack(track, _localStream!);
      }
    } catch (e) {
      debugPrint('getUserMedia failed: $e');
    }
  }

  Future<void> createOffer() async {
    final offer = await _peerConnection!.createOffer(_sdpConstraints);
    await _peerConnection!.setLocalDescription(offer);
    _signaling.sendOffer(offer);
  }

  Future<void> _handleOffer(RTCSessionDescription offer) async {
    await _peerConnection!.setRemoteDescription(offer);
    final answer = await _peerConnection!.createAnswer(_sdpConstraints);
    await _peerConnection!.setLocalDescription(answer);
    _signaling.sendAnswer(answer);
  }

  Future<void> _handleAnswer(RTCSessionDescription answer) async {
    await _peerConnection!.setRemoteDescription(answer);
  }

  Future<void> _handleIceCandidate(RTCIceCandidate candidate) async {
    await _peerConnection!.addCandidate(candidate);
  }

  Future<void> toggleCamera() async {
    final tracks = _localStream?.getVideoTracks();
    if (tracks != null && tracks.isNotEmpty) {
      await Helper.switchCamera(tracks.first);
    }
  }

  Future<void> toggleMicrophone(bool enabled) async {
    _localStream?.getAudioTracks().forEach((t) => t.enabled = enabled);
  }

  Future<void> toggleVideo(bool enabled) async {
    _localStream?.getVideoTracks().forEach((t) => t.enabled = enabled);
  }

  // Talk-back: Viewer sends audio back to Monitor
  Future<void> startTalkback() async {
    if (_talkbackStream != null || isMonitor) return;
    try {
      _talkbackStream = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true},
        'video': false,
      });
      for (final track in _talkbackStream!.getAudioTracks()) {
        await _peerConnection?.addTrack(track, _talkbackStream!);
      }
    } catch (e) {
      debugPrint('Talk-back start failed: $e');
    }
  }

  Future<void> stopTalkback() async {
    _talkbackStream?.getTracks().forEach((t) => t.stop());
    await _talkbackStream?.dispose();
    _talkbackStream = null;
  }

  // Audio level for noise alert on Monitor
  Future<double> getAudioLevel() async {
    if (_peerConnection == null || !isMonitor) return 0;
    try {
      final stats = await _peerConnection!.getStats();
      for (final stat in stats) {
        if (stat.type == 'media-source') {
          final level = stat.values['audioLevel'];
          if (level != null) return (level as num).toDouble();
        }
      }
    } catch (_) {}
    return 0;
  }

  // Connection quality stats
  Future<ConnectionStats> getConnectionStats() async {
    if (_peerConnection == null) return const ConnectionStats();
    try {
      final stats = await _peerConnection!.getStats();
      double rtt = 0;
      double bitrateKbps = 0;
      double packetLoss = 0;
      final now = DateTime.now();

      for (final stat in stats) {
        if (stat.type == 'candidate-pair') {
          final nominated = stat.values['nominated'] as bool? ?? false;
          if (nominated) {
            final r = stat.values['currentRoundTripTime'];
            if (r != null) rtt = (r as num).toDouble() * 1000;
          }
        }

        final rtpType = isMonitor ? 'outbound-rtp' : 'inbound-rtp';
        if (stat.type == rtpType) {
          final mediaType = stat.values['mediaType'] as String? ?? '';
          if (mediaType == 'video') {
            final key = isMonitor ? 'bytesSent' : 'bytesReceived';
            final bytes = stat.values[key] as int? ?? 0;
            if (_lastStatsTime != null && _lastBytes > 0) {
              final elapsed =
                  now.difference(_lastStatsTime!).inMilliseconds / 1000.0;
              if (elapsed > 0) {
                bitrateKbps = (bytes - _lastBytes) * 8 / elapsed / 1000;
              }
            }
            _lastBytes = bytes;
          }
          if (!isMonitor) {
            final lost = stat.values['packetsLost'] as int? ?? 0;
            final recv = stat.values['packetsReceived'] as int? ?? 0;
            if (lost + recv > 0) packetLoss = lost / (lost + recv) * 100;
          }
        }
      }

      _lastStatsTime = now;
      return ConnectionStats(
        bitrateKbps: bitrateKbps.clamp(0, double.infinity),
        rttMs: rtt,
        packetLossPercent: packetLoss,
      );
    } catch (e) {
      debugPrint('getStats error: $e');
      return const ConnectionStats();
    }
  }

  Future<void> dispose() async {
    await stopTalkback();
    await _localStream?.dispose();
    await _peerConnection?.close();
    _localStream = null;
    _peerConnection = null;
  }
}
