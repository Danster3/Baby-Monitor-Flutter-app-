import 'package:flutter_webrtc/flutter_webrtc.dart';

enum SignalingState { idle, waiting, connected, disconnected, error }

/// Common interface for both monitor (server) and viewer (client) signaling.
abstract class SignalingBase {
  Function(RTCSessionDescription)? onOfferReceived;
  Function(RTCSessionDescription)? onAnswerReceived;
  Function(RTCIceCandidate)? onIceCandidateReceived;
  Function(SignalingState)? onStateChanged;

  /// Called on the viewer side when the monitor sends an audio level update.
  Function(double level)? onNoiseLevelReceived;

  void sendOffer(RTCSessionDescription offer) {}
  void sendAnswer(RTCSessionDescription answer) {}
  void sendIceCandidate(RTCIceCandidate candidate) {}

  /// Called on the monitor side to push the current audio level to the viewer.
  void sendNoiseLevel(double level) {}

  void dispose();
}
