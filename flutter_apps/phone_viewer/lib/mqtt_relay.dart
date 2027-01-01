import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class PhoneMqttRelay {
  PhoneMqttRelay({
    required this.roomCode,
    required this.onFrame,
    required this.onStatusJson,
    required this.onStateChanged,
    this.onAudio,
    this.onWebRtcSignal,
  });

  final String roomCode;
  final void Function(Uint8List jpeg) onFrame;
  final void Function(String json) onStatusJson;
  final void Function(bool connected, String status) onStateChanged;
  final void Function(Uint8List pcm)? onAudio;
  final void Function(String kind, String jsonPayload)? onWebRtcSignal;

  static const List<List<Object>> _brokers = [
    ['broker.emqx.io', 1883],
    ['broker.hivemq.com', 1883],
  ];

  bool _running = false;
  bool _connected = false;
  Socket? _socket;
  Timer? _pingTimer;
  int _brokerIndex = 0;

  bool get isConnected => _connected;

  void start() {
    if (_running) return;
    _running = true;
    _connectLoop();
  }

  void stop() {
    _running = false;
    _connected = false;
    _pingTimer?.cancel();
    _pingTimer = null;
    try {
      _socket?.destroy();
    } catch (_) {}
    _socket = null;
  }

  void sendCommand(String query) {
    if (!_connected || _socket == null) return;
    _publish('kidstvguard/$roomCode/cmd', utf8.encode(query));
  }

  void sendWebRtcSignal(String subtopic, String jsonPayload) {
    if (!_connected || _socket == null) return;
    _publish('kidstvguard/$roomCode/webrtc/$subtopic', utf8.encode(jsonPayload));
  }

  Future<void> _connectLoop() async {
    while (_running) {
      final broker = _brokers[_brokerIndex % _brokers.length];
      _brokerIndex++;
      final host = broker[0] as String;
      final port = broker[1] as int;

      try {
        onStateChanged(false, 'Connecting cloud relay ($host)...');
        final s = await Socket.connect(host, port, timeout: const Duration(seconds: 8));
        s.setOption(SocketOption.tcpNoDelay, true);
        _socket = s;

        final clientId = 'ktvg_ph_${roomCode}_${Random().nextInt(9000) + 1000}';
        s.add(_buildConnectPacket(clientId));
        await s.flush();

        final buffer = <int>[];
        bool connacked = false;

        final completer = Completer<void>();
        s.listen(
          (chunk) {
            buffer.addAll(chunk);
            while (buffer.length >= 2) {
              final header = buffer[0];
              final remInfo = _decodeRemainingLength(buffer, 1);
              if (remInfo == null) return;
              final remLen = remInfo[0];
              final headerLen = 1 + remInfo[1];
              if (buffer.length < headerLen + remLen) return;

              final payload = Uint8List.fromList(
                buffer.sublist(headerLen, headerLen + remLen),
              );
              buffer.removeRange(0, headerLen + remLen);

              final packetType = header & 0xF0;
              if (!connacked && packetType == 0x20) {
                if (payload.length >= 2 && payload[1] == 0) {
                  connacked = true;
                  _connected = true;
                  onStateChanged(true, 'Cloud Relay Connected (Room: $roomCode)');
                  s.add(_buildSubscribePacket(1, 'kidstvguard/$roomCode/frame'));
                  s.add(_buildSubscribePacket(2, 'kidstvguard/$roomCode/status'));
                  s.add(_buildSubscribePacket(3, 'kidstvguard/$roomCode/audio'));
                  s.add(_buildSubscribePacket(4, 'kidstvguard/$roomCode/webrtc/offer'));
                  s.add(_buildSubscribePacket(5, 'kidstvguard/$roomCode/webrtc/ice/tv'));
                  _pingTimer?.cancel();
                  _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
                    if (_connected && _socket != null) {
                      try {
                        _socket!.add([0xC0, 0x00]);
                      } catch (_) {}
                    }
                  });
                } else {
                  if (!completer.isCompleted) completer.complete();
                  return;
                }
              } else if (packetType == 0x30 && payload.length >= 2) {
                final topicLen = (payload[0] << 8) | payload[1];
                var pos = 2 + topicLen;
                final qos = (header >> 1) & 0x03;
                if (qos > 0) pos += 2;
                if (pos <= payload.length) {
                  final topic = utf8.decode(payload.sublist(2, 2 + topicLen));
                  final body = Uint8List.fromList(payload.sublist(pos));
                  if (topic.endsWith('/frame')) {
                    onFrame(body);
                  } else if (topic.endsWith('/status')) {
                    onStatusJson(utf8.decode(body));
                  } else if (topic.endsWith('/audio')) {
                    onAudio?.call(body);
                  } else if (topic.endsWith('/webrtc/offer')) {
                    onWebRtcSignal?.call('offer', utf8.decode(body));
                  } else if (topic.endsWith('/webrtc/ice/tv')) {
                    onWebRtcSignal?.call('ice', utf8.decode(body));
                  }
                }
              }
            }
          },
          onError: (_) {
            if (!completer.isCompleted) completer.complete();
          },
          onDone: () {
            if (!completer.isCompleted) completer.complete();
          },
          cancelOnError: true,
        );

        await completer.future;
      } catch (_) {
      } finally {
        _connected = false;
        _pingTimer?.cancel();
        try {
          _socket?.destroy();
        } catch (_) {}
        _socket = null;
        if (_running) {
          onStateChanged(false, 'Reconnecting cloud relay...');
          await Future<void>.delayed(const Duration(seconds: 3));
        }
      }
    }
  }

  void _publish(String topic, List<int> payload) {
    try {
      final topicBytes = utf8.encode(topic);
      final remLen = 2 + topicBytes.length + payload.length;
      final out = BytesBuilder();
      out.addByte(0x30);
      _writeRemainingLength(out, remLen);
      out.addByte((topicBytes.length >> 8) & 0xFF);
      out.addByte(topicBytes.length & 0xFF);
      out.add(topicBytes);
      out.add(payload);
      _socket?.add(out.takeBytes());
    } catch (_) {
      _connected = false;
    }
  }

  Uint8List _buildConnectPacket(String clientId) {
    final idBytes = utf8.encode(clientId);
    final body = BytesBuilder()
      ..add([0x00, 0x04, 0x4D, 0x51, 0x54, 0x54]) // MQTT
      ..addByte(0x04) // 3.1.1
      ..addByte(0x02) // Clean session
      ..add([0x00, 0x3C]) // KeepAlive 60s
      ..addByte((idBytes.length >> 8) & 0xFF)
      ..addByte(idBytes.length & 0xFF)
      ..add(idBytes);
    final bodyBytes = body.takeBytes();
    final out = BytesBuilder()..addByte(0x10);
    _writeRemainingLength(out, bodyBytes.length);
    out.add(bodyBytes);
    return out.takeBytes();
  }

  Uint8List _buildSubscribePacket(int msgId, String topic) {
    final topicBytes = utf8.encode(topic);
    final remLen = 2 + 2 + topicBytes.length + 1;
    final out = BytesBuilder()..addByte(0x82);
    _writeRemainingLength(out, remLen);
    out.addByte((msgId >> 8) & 0xFF);
    out.addByte(msgId & 0xFF);
    out.addByte((topicBytes.length >> 8) & 0xFF);
    out.addByte(topicBytes.length & 0xFF);
    out.add(topicBytes);
    out.addByte(0x00);
    return out.takeBytes();
  }

  List<int>? _decodeRemainingLength(List<int> buf, int start) {
    var multiplier = 1;
    var value = 0;
    var count = 0;
    while (true) {
      if (start + count >= buf.length) return null;
      final encoded = buf[start + count];
      count++;
      value += (encoded & 127) * multiplier;
      if ((encoded & 128) == 0) break;
      multiplier *= 128;
      if (count > 4) return null;
    }
    return [value, count];
  }

  void _writeRemainingLength(BytesBuilder out, int len) {
    var x = len;
    do {
      var encoded = x % 128;
      x ~/= 128;
      if (x > 0) encoded |= 128;
      out.addByte(encoded);
    } while (x > 0);
  }
}
