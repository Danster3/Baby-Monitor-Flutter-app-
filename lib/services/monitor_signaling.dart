import 'dart:io';
import 'dart:convert';
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'signaling_base.dart';

export 'signaling_base.dart';

const _mdnsServiceType = '_babymonitor._tcp';
const _mdnsServiceName = 'BabyMonitor';

/// Runs a local WebSocket server on the monitor phone and advertises
/// it via mDNS so the viewer can find it automatically â€” no IP needed.
class MonitorSignaling extends SignalingBase {
  HttpServer? _server;
  WebSocket? _viewerSocket;
  BonsoirBroadcast? _broadcast;
  final int port;

  String? localIp;

  MonitorSignaling({this.port = 8080});

  Future<void> start() async {
    localIp = await _getLocalIp();
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    onStateChanged?.call(SignalingState.waiting);
    _startMdnsBroadcast();

    _server!.listen((HttpRequest req) async {
      if (!WebSocketTransformer.isUpgradeRequest(req)) {
        req.response
          ..statusCode = HttpStatus.badRequest
          ..close();
        return;
      }

      final ws = await WebSocketTransformer.upgrade(req);
      _viewerSocket = ws;
      debugPrint('[Monitor] Viewer connected');
      onStateChanged?.call(SignalingState.connected);

      ws.listen(
        _onMessage,
        onDone: () {
          debugPrint('[Monitor] Viewer disconnected');
          _viewerSocket = null;
          onStateChanged?.call(SignalingState.disconnected);
        },
        onError: (e) {
          debugPrint('[Monitor] WebSocket error: $e');
          onStateChanged?.call(SignalingState.error);
        },
        cancelOnError: true,
      );
    });

    debugPrint('[Monitor] Signaling server listening on $localIp:$port');
  }

  void _onMessage(dynamic raw) {
    final msg = jsonDecode(raw as String) as Map<String, dynamic>;
    final type = msg['type'] as String;
    final payload = msg['payload'] as Map<String, dynamic>;

    switch (type) {
      case 'video_toggle':
        final enabled = msg['payload']['enabled'] as bool;
        onVideoToggleReceived?.call(enabled);
        break;
      case 'answer':
        onAnswerReceived?.call(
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
    }
  }

  @override
  void sendOffer(RTCSessionDescription offer) {
    _send({
      'type': 'offer',
      'payload': {'sdp': offer.sdp, 'type': offer.type},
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

  /// Called when viewer requests to enable/disable video.
  Function(bool enabled)? onVideoToggleReceived;

  @override
  void sendNoiseLevel(double level) {
    _send({'type': 'noise_level', 'payload': {'level': level}});
  }

  void _send(Map<String, dynamic> msg) {
    try {
      _viewerSocket?.add(jsonEncode(msg));
    } catch (e) {
      debugPrint('[Monitor] Send error: $e');
    }
  }

  Future<void> _startMdnsBroadcast() async {
    try {
      final service = BonsoirService(
        name: _mdnsServiceName,
        type: _mdnsServiceType,
        port: port,
      );
      _broadcast = BonsoirBroadcast(service: service);
      await _broadcast!.ready;
      await _broadcast!.start();
      debugPrint('[Monitor] mDNS broadcast started: $_mdnsServiceName');
    } catch (e) {
      debugPrint('[Monitor] mDNS broadcast failed: $e');
    }
  }

  /// Discovers the device's local WiFi IPv4 address.
  Future<String?> _getLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      for (final iface in interfaces) {
        // Prefer wlan (WiFi) interfaces
        if (iface.name.toLowerCase().contains('wlan') ||
            iface.name.toLowerCase().contains('wifi') ||
            iface.name.toLowerCase().contains('en0')) {
          for (final addr in iface.addresses) {
            if (!addr.isLoopback) return addr.address;
          }
        }
      }
      // Fallback: first non-loopback IPv4
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) return addr.address;
        }
      }
    } catch (e) {
      debugPrint('Could not get local IP: $e');
    }
    return null;
  }

  @override
  void dispose() {
    _broadcast?.stop();
    _viewerSocket?.close();
    _server?.close(force: true);
    _broadcast = null;
    _viewerSocket = null;
    _server = null;
  }
}
