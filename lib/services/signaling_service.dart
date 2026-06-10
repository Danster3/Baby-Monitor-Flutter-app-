import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'dart:convert';
import 'dart:async';

enum SignalingState { idle, waiting, connected, disconnected, error }

class SignalingService {
  WebSocketChannel? _channel;
  final String _serverUrl;
  final String _roomCode;
  final String _role; // 'monitor' or 'viewer'

  // Callbacks
  Function(RTCSessionDescription)? onOfferReceived;
  Function(RTCSessionDescription)? onAnswerReceived;
  Function(RTCIceCandidate)? onIceCandidateReceived;
  Function(SignalingState)? onStateChanged;

  SignalingService({
    required String serverUrl,
    required String roomCode,
    required String role,
  })  : _serverUrl = serverUrl,
        _roomCode = roomCode,
        _role = role;

  Future<void> connect() async {
    try {
      _channel = WebSocketChannel.connect(Uri.parse(_serverUrl));

      _channel!.stream.listen(
        _onMessage,
        onError: (e) {
          debugPrint('Signaling error: $e');
          onStateChanged?.call(SignalingState.error);
        },
        onDone: () {
          debugPrint('Signaling connection closed');
          onStateChanged?.call(SignalingState.disconnected);
        },
      );

      // Join the room
      _send({'type': 'join', 'room': _roomCode, 'role': _role});
    } catch (e) {
      debugPrint('Failed to connect to signaling server: $e');
      onStateChanged?.call(SignalingState.error);
    }
  }

  void _onMessage(dynamic raw) {
    final msg = jsonDecode(raw as String) as Map<String, dynamic>;
    final type = msg['type'] as String;

    switch (type) {
      case 'waiting':
        onStateChanged?.call(SignalingState.waiting);
        break;

      case 'ready':
        onStateChanged?.call(SignalingState.connected);
        break;

      case 'peer_disconnected':
        onStateChanged?.call(SignalingState.disconnected);
        break;

      case 'offer':
        final payload = msg['payload'] as Map<String, dynamic>;
        onOfferReceived?.call(
          RTCSessionDescription(payload['sdp'] as String, payload['type'] as String),
        );
        break;

      case 'answer':
        final payload = msg['payload'] as Map<String, dynamic>;
        onAnswerReceived?.call(
          RTCSessionDescription(payload['sdp'] as String, payload['type'] as String),
        );
        break;

      case 'ice_candidate':
        final payload = msg['payload'] as Map<String, dynamic>;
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

  void sendOffer(RTCSessionDescription offer) {
    _send({
      'type': 'offer',
      'payload': {'sdp': offer.sdp, 'type': offer.type},
    });
  }

  void sendAnswer(RTCSessionDescription answer) {
    _send({
      'type': 'answer',
      'payload': {'sdp': answer.sdp, 'type': answer.type},
    });
  }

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

  void _send(Map<String, dynamic> msg) {
    _channel?.sink.add(jsonEncode(msg));
  }

  void dispose() {
    _channel?.sink.close();
    _channel = null;
  }
}
