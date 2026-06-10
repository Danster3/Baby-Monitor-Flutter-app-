import 'dart:async';
import 'dart:convert';
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'signaling_base.dart';

export 'signaling_base.dart';

const _mdnsServiceType = '_babymonitor._tcp';

/// Connects to the monitor phone's local WebSocket server.
/// Can discover the monitor automatically via mDNS (no IP needed),
/// or fall back to a manually supplied IP.
class ViewerSignaling extends SignalingBase {
  WebSocketChannel? _channel;
  BonsoirDiscovery? _discovery;
  Timer? _pingTimer;

  /// Auto-discovers the monitor via mDNS and connects.
  /// [onSearching] is called while scanning, [onFound] when an IP is resolved.
  Future<void> discover({
    Function()? onSearching,
    Function(String ip)? onFound,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    onSearching?.call();
    try {
      _discovery = BonsoirDiscovery(type: _mdnsServiceType);
      await _discovery!.ready;
      await _discovery!.start();

      await for (final event
          in _discovery!.eventStream!.timeout(timeout)) {
        if (event.type ==
            BonsoirDiscoveryEventType.discoveryServiceResolved) {
          final service = event.service;
          if (service is ResolvedBonsoirService) {
            final ip = service.host;
            final port = service.port;
            debugPrint('[Viewer] mDNS found monitor at $ip:$port');
            _discovery?.stop();
            _discovery = null;
            if (ip != null) {
              onFound?.call(ip);
              await connect(ip, port: port);
            }
            return;
          }
        }
      }
      // Timed out without finding the service
      debugPrint('[Viewer] mDNS discovery timed out');
      onStateChanged?.call(SignalingState.error);
    } catch (e) {
      debugPrint('[Viewer] mDNS discovery error: $e');
      onStateChanged?.call(SignalingState.error);
    } finally {
      _discovery?.stop();
      _discovery = null;
    }
  }

  Future<void> connect(String monitorIp, {int port = 8080}) async {
    try {
      _channel = WebSocketChannel.connect(
        Uri.parse('ws://$monitorIp:$port'),
      );

      // Wait for the handshake to confirm
      await _channel!.ready;
      debugPrint('[Viewer] Connected to monitor at $monitorIp:$port');
      onStateChanged?.call(SignalingState.connected);

      // Keep the WebSocket alive while backgrounded so Android doesn't
      // close the idle socket. The monitor ignores unknown message types.
      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        try {
          _channel?.sink.add(jsonEncode({'type': 'ping', 'payload': {}}));
        } catch (_) {}
      });

      _channel!.stream.listen(
        _onMessage,
        onDone: () {
          debugPrint('[Viewer] Monitor disconnected');
          onStateChanged?.call(SignalingState.disconnected);
        },
        onError: (e) {
          debugPrint('[Viewer] WebSocket error: $e');
          onStateChanged?.call(SignalingState.error);
        },
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('[Viewer] Connection failed: $e');
      onStateChanged?.call(SignalingState.error);
    }
  }

  void _onMessage(dynamic raw) {
    final msg = jsonDecode(raw as String) as Map<String, dynamic>;
    final type = msg['type'] as String;
    final payload = msg['payload'] as Map<String, dynamic>;

    switch (type) {
      case 'offer':
        onOfferReceived?.call(
          RTCSessionDescription(
            payload['sdp'] as String,
            payload['type'] as String,
          ),
        );
        break;
      case 'ice_candidate':
        onIceCandidateReceived?.call(
          RTCIceCandidate(
            payload['candidate'] as String,
            payload['sdpMid'] as String?,
            payload['sdpMLineIndex'] as int?,
          ),
        );
        break;
      case 'noise_level':
        final level = (payload['level'] as num).toDouble();
        onNoiseLevelReceived?.call(level);
        break;
    }
  }

  @override
  void sendAnswer(RTCSessionDescription answer) {
    _send({
      'type': 'answer',
      'payload': {'sdp': answer.sdp, 'type': answer.type},
    });
  }

  @override
  void sendIceCandidate(RTCIceCandidate candidate) {
    _send({
      'type': 'ice_candidate',
      'payload': {
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      },
    });
  }

  /// Sends a video-enable/disable command to the monitor.
  void sendVideoToggle(bool enabled) {
    _send({'type': 'video_toggle', 'payload': {'enabled': enabled}});
  }

  void _send(Map<String, dynamic> msg) {
    try {
      _channel?.sink.add(jsonEncode(msg));
    } catch (e) {
      debugPrint('[Viewer] Send error: $e');
    }
  }

  @override
  void dispose() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _discovery?.stop();
    _channel?.sink.close();
    _discovery = null;
    _channel = null;
  }
}
