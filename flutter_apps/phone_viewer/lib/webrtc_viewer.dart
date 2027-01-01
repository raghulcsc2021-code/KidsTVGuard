import 'dart:convert';

import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Receives a low-latency P2P WebRTC video stream from the TV client.
/// Signaling travels over the existing MQTT relay topics.
class WebRtcViewer {
  WebRtcViewer({
    required this.sendSignal,
    required this.onStateChanged,
  });

  final void Function(String subtopic, String jsonPayload) sendSignal;
  final void Function(bool connected) onStateChanged;

  final RTCVideoRenderer renderer = RTCVideoRenderer();
  RTCPeerConnection? _pc;
  final List<RTCIceCandidate> _pendingIce = [];
  bool _initialized = false;
  bool _connected = false;
  bool _hasRemoteDesc = false;

  bool get isConnected => _connected;

  Future<void> initialize() async {
    if (_initialized) return;
    await renderer.initialize();
    _initialized = true;
  }

  /// Asks the TV client to create a fresh WebRTC SDP offer.
  void requestStream() {
    sendSignal('req', jsonEncode({'action': 'start'}));
  }

  /// Handles incoming signaling messages from MQTT relay ('offer' or 'ice').
  Future<void> handleSignal(String kind, String jsonStr) async {
    try {
      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      if (kind == 'offer') {
        final sdp = data['sdp'] as String?;
        if (sdp != null && sdp.isNotEmpty) {
          await _handleOffer(sdp);
        }
      } else if (kind == 'ice') {
        final candidate = data['candidate'] as String?;
        final sdpMid = (data['sdpMid'] as String?) ?? '0';
        final sdpMLineIndex = (data['sdpMLineIndex'] as num?)?.toInt() ?? 0;
        if (candidate != null && candidate.isNotEmpty) {
          final ice = RTCIceCandidate(candidate, sdpMid, sdpMLineIndex);
          if (_pc != null && _hasRemoteDesc) {
            await _pc!.addCandidate(ice);
          } else if (_pendingIce.length < 64) {
            _pendingIce.add(ice);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _handleOffer(String sdp) async {
    await initialize();
    await closePeer();
    _hasRemoteDesc = false;

    final config = <String, dynamic>{
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
        {'urls': 'stun:stun1.l.google.com:19302'},
      ],
      'sdpSemantics': 'unified-plan',
    };

    final pc = await createPeerConnection(config);
    _pc = pc;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
      sendSignal(
        'ice/phone',
        jsonEncode({
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid ?? '0',
          'sdpMLineIndex': candidate.sdpMLineIndex ?? 0,
        }),
      );
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (event.streams.isNotEmpty) {
        renderer.srcObject = event.streams.first;
      }
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      final isLive = state == RTCPeerConnectionState.RTCPeerConnectionStateConnected;
      if (_connected != isLive) {
        _connected = isLive;
        onStateChanged(isLive);
      }
    };

    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    _hasRemoteDesc = true;

    for (final ice in _pendingIce) {
      try {
        await pc.addCandidate(ice);
      } catch (_) {}
    }
    _pendingIce.clear();

    final answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);

    sendSignal(
      'answer',
      jsonEncode({
        'type': 'answer',
        'sdp': answer.sdp,
      }),
    );
  }

  Future<void> closePeer() async {
    _pendingIce.clear();
    _hasRemoteDesc = false;
    if (_connected) {
      _connected = false;
      onStateChanged(false);
    }
    try {
      renderer.srcObject = null;
    } catch (_) {}
    try {
      await _pc?.close();
      await _pc?.dispose();
    } catch (_) {}
    _pc = null;
  }

  Future<void> dispose() async {
    try {
      sendSignal('req', jsonEncode({'action': 'stop'}));
    } catch (_) {}
    await closePeer();
    if (_initialized) {
      try {
        await renderer.dispose();
      } catch (_) {}
      _initialized = false;
    }
  }
}
