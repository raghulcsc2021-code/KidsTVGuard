import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'gemini_agent.dart';
import 'mqtt_relay.dart';
import 'premium_features_page.dart';


class DiscoveredTv {
  DiscoveredTv({
    required this.ip,
    required this.port,
    required this.deviceName,
    this.roomCode = '',
  });

  final String ip;
  final int port;
  final String deviceName;
  final String roomCode;

  String get url => 'http://$ip:$port';
}

class PhoneViewerHomePage extends StatefulWidget {
  const PhoneViewerHomePage({super.key});

  @override
  State<PhoneViewerHomePage> createState() => _PhoneViewerHomePageState();
}

class _PhoneViewerHomePageState extends State<PhoneViewerHomePage> {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.kidstvguard.flutter.phone_viewer/native');

  final TextEditingController _urlController =
      TextEditingController(text: 'http://192.168.1.50:8080');
  final TextEditingController _roomCodeController = TextEditingController();
  final TextEditingController _messageController = TextEditingController();
  final TextEditingController _geminiKeyController = TextEditingController();
  final TextEditingController _geminiPromptController = TextEditingController();
  final ValueNotifier<Uint8List?> _frameNotifier = ValueNotifier<Uint8List?>(null);

  Timer? _pollTimer;
  Timer? _countdownTimer;
  Timer? _fpsTimer;
  HttpClient? _streamClient;
  StreamSubscription<List<int>>? _streamSub;
  WebSocket? _videoWs;
  StreamSubscription<dynamic>? _videoWsSub;
  PhoneMqttRelay? _mqttRelay;

  bool _streamActive = false;
  bool _useRelayMode = false;
  bool _connected = false;
  bool _reachabilityOk = false;
  bool _scanning = false;
  bool _audioEnabled = true;
  bool _audioStarted = false;
  bool _tvAudioActive = false;
  bool _castingOnTv = false;
  bool _remoteControlReady = false;
  bool _locked = false;
  bool _mouseMode = false;

  int _safetyScore = 100;
  int _timerRemainingSec = 0;
  int _timerTotalSec = 0;
  int _fps = 0;
  int _framesInWindow = 0;
  int _audioSampleRate = 16000;

  String _deviceName = 'Android TV';
  String _eyeStrainRisk = 'LOW';
  String _streamQuality = 'Auto';
  final GeminiHeliumAgent _geminiAgent = GeminiHeliumAgent();
  String _geminiModel = 'gemini-helium';
  bool _geminiBusy = false;
  String _geminiReply = 'Save Gemini API key, then tap Analyze.';

  final List<DiscoveredTv> _discoveredTvs = <DiscoveredTv>[];
  DateTime? _lastFrameAt;
  DateTime _lastMouseSend = DateTime.fromMillisecondsSinceEpoch(0);
  double _pendingMouseDx = 0;
  double _pendingMouseDy = 0;

  String get _baseUrl {
    var raw = _urlController.text.trim().replaceAll(RegExp(r'/$'), '');
    if (raw.isEmpty) return '';
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'http://$raw';
    }
    final uri = Uri.tryParse(raw);
    if (uri != null && !uri.hasPort && uri.scheme == 'http') {
      raw = '$raw:8080';
    }
    return raw;
  }

  @override
  void initState() {
    super.initState();
    _loadSavedPrefs();
  }

  Future<void> _loadSavedPrefs() async {
    try {
      final savedKey = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'gemini_api_key'});
      final savedUrl = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_tv_url'});
      final savedRoom = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_room_code'});
      if (!mounted) return;
      if (savedKey != null && savedKey.isNotEmpty) _geminiKeyController.text = savedKey;
      if (savedUrl != null && savedUrl.isNotEmpty) _urlController.text = savedUrl;
      if (savedRoom != null && savedRoom.isNotEmpty) _roomCodeController.text = savedRoom;
    } catch (_) {}
  }

  Future<void> _savePref(String key, String value) async {
    try {
      await _nativeChannel.invokeMethod('savePref', {'key': key, 'value': value});
    } catch (_) {}
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _scanWifiForTvs() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _discoveredTvs.clear();
    });
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      final payload = utf8.encode('KIDSTVGUARD_DISCOVER');
      final targets = <InternetAddress>{InternetAddress('255.255.255.255')};
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
        );
        for (final iface in interfaces) {
          for (final addr in iface.addresses) {
            final parts = addr.address.split('.');
            if (parts.length == 4) {
              targets.add(InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'));
            }
          }
        }
      } catch (_) {}

      final seen = <String>{};
      final sub = socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg == null) return;
          try {
            final json = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
            if (json['app'] == 'KidsTVGuard') {
              final ip = dg.address.address;
              final rc = (json['roomCode'] as String?) ?? '';
              if (rc.isNotEmpty) {
                _roomCodeController.text = rc;
                _savePref('last_room_code', rc);
              }
              if (seen.add(ip) && mounted) {
                setState(() {
                  _discoveredTvs.add(DiscoveredTv(
                    ip: ip,
                    port: (json['port'] as num?)?.toInt() ?? 8080,
                    deviceName: (json['deviceName'] as String?) ?? 'Android TV',
                    roomCode: rc,
                  ));
                });
              }
            }
          } catch (_) {}
        }
      });

      for (final target in targets) {
        try {
          socket.send(payload, target, 45678);
        } catch (_) {}
      }
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      await sub.cancel();

      if (mounted && _discoveredTvs.isNotEmpty) {
        _urlController.text = _discoveredTvs.first.url;
        _connect();
      } else if (mounted) {
        _showSnack('No TV found on Wi-Fi');
      }
    } catch (e) {
      _showSnack('Scan failed: $e');
    } finally {
      socket?.close();
      if (mounted) setState(() => _scanning = false);
    }
  }

  void _connect() {
    _disconnect(silent: true);

    if (_useRelayMode) {
      final code = _roomCodeController.text.trim();
      if (code.length < 4) {
        _showSnack('Enter 6-digit Room Code shown on TV');
        return;
      }
      _savePref('last_room_code', code);
      setState(() {
        _connected = true;
        _reachabilityOk = false;
      });
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _connected && _timerRemainingSec > 0) {
          setState(() => _timerRemainingSec--);
        }
      });
      _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {
          _fps = _framesInWindow;
          _framesInWindow = 0;
        });
      });

      _mqttRelay = PhoneMqttRelay(
        roomCode: code,
        onFrame: (jpeg) {
          if (!_connected) return;
          _lastFrameAt = DateTime.now();
          _framesInWindow++;
          _frameNotifier.value = jpeg;
        },
        onStatusJson: (jsonStr) {
          try {
            _applyStatusMap(jsonDecode(jsonStr) as Map<String, dynamic>);
          } catch (_) {}
        },
        onStateChanged: (ok, _) {
          if (mounted) setState(() => _reachabilityOk = ok);
        },
      )..start();
      return;
    }

    final url = _baseUrl;
    if (url.isEmpty) return;
    _savePref('last_tv_url', url);
    setState(() {
      _connected = true;
      _reachabilityOk = false;
    });

    _pollStatus();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _pollStatus());
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _connected && _timerRemainingSec > 0) {
        setState(() => _timerRemainingSec--);
      }
    });
    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _fps = _framesInWindow;
        _framesInWindow = 0;
      });
      if (_connected) {
        final stale = _lastFrameAt == null ||
            DateTime.now().difference(_lastFrameAt!).inSeconds >= 3;
        if (stale && !_streamActive) {
          _startVideoStream();
        } else if (stale) {
          _fetchSingleFrame();
        }
      }
    });

    _startVideoStream();
    if (_audioEnabled) _startAudio();
  }

  void _disconnect({bool silent = false, bool updateUi = true}) {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    _fpsTimer?.cancel();
    _mqttRelay?.stop();
    _mqttRelay = null;
    _stopVideoStream();
    _stopAudio();
    _frameNotifier.value = null;
    if (!updateUi || !mounted) return;
    setState(() {
      _connected = false;
      _reachabilityOk = false;
      _fps = 0;
    });
    if (!silent) _showSnack('Disconnected');
  }

  Future<void> _startAudio() async {
    if (!_connected || !_audioEnabled) return;
    try {
      _audioStarted = true;
      await _nativeChannel.invokeMethod('startAudio', {
        'url': '$_baseUrl/audio',
        'sampleRate': _audioSampleRate,
      });
    } catch (_) {
      _audioStarted = false;
    }
  }

  Future<void> _stopAudio() async {
    _audioStarted = false;
    try {
      await _nativeChannel.invokeMethod('stopAudio');
    } catch (_) {}
  }

  void _toggleAudio() {
    setState(() => _audioEnabled = !_audioEnabled);
    if (_audioEnabled && _connected) {
      _startAudio();
    } else {
      _stopAudio();
    }
  }

  void _stopVideoStream() {
    _streamActive = false;
    _videoWsSub?.cancel();
    _videoWsSub = null;
    try {
      _videoWs?.close();
    } catch (_) {}
    _videoWs = null;
    _streamSub?.cancel();
    _streamSub = null;
    _streamClient?.close(force: true);
    _streamClient = null;
  }

  Future<void> _startVideoStream() async {
    if (!_connected || _streamActive) return;
    _streamActive = true;

    try {
      final baseUri = Uri.parse(_baseUrl);
      final wsScheme = baseUri.scheme == 'https' ? 'wss' : 'ws';
      final wsUri = baseUri.replace(scheme: wsScheme, path: '/ws_video');
      final ws = await WebSocket.connect(wsUri.toString())
          .timeout(const Duration(seconds: 5));
      if (!_connected) {
        await ws.close();
        _streamActive = false;
        return;
      }
      _videoWs = ws;
      _videoWsSub = ws.listen(
        (dynamic data) {
          if (!_connected) return;
          if (data is List<int> && data.isNotEmpty) {
            _lastFrameAt = DateTime.now();
            _framesInWindow++;
            _frameNotifier.value = data is Uint8List ? data : Uint8List.fromList(data);
          }
        },
        onError: (_) => _stopVideoStream(),
        onDone: () => _stopVideoStream(),
        cancelOnError: true,
      );
      return;
    } catch (_) {
      _videoWs = null;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false;
    _streamClient = client;
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/stream'));
      final res = await req.close();
      if (res.statusCode != 200) {
        _stopVideoStream();
        return;
      }
      final buffer = <int>[];
      int? soiIndex;
      _streamSub = res.listen(
        (chunk) {
          if (!_connected) return;
          buffer.addAll(chunk);
          if (buffer.length > 2 * 1024 * 1024) {
            buffer.clear();
            soiIndex = null;
            return;
          }
          while (true) {
            if (soiIndex == null) {
              var idx = 0;
              var found = -1;
              while (true) {
                idx = buffer.indexOf(0xFF, idx);
                if (idx == -1 || idx >= buffer.length - 1) break;
                if (buffer[idx + 1] == 0xD8) {
                  found = idx;
                  break;
                }
                idx++;
              }
              if (found == -1) {
                if (buffer.length > 2) buffer.removeRange(0, buffer.length - 1);
                break;
              }
              if (found > 0) buffer.removeRange(0, found);
              soiIndex = 0;
            }
            var eoiSearch = soiIndex! + 2;
            var eoiIndex = -1;
            while (true) {
              eoiSearch = buffer.indexOf(0xFF, eoiSearch);
              if (eoiSearch == -1 || eoiSearch >= buffer.length - 1) break;
              if (buffer[eoiSearch + 1] == 0xD9) {
                eoiIndex = eoiSearch + 2;
                break;
              }
              eoiSearch++;
            }
            if (eoiIndex == -1) break;
            final frame = Uint8List.fromList(buffer.sublist(0, eoiIndex));
            buffer.removeRange(0, eoiIndex);
            soiIndex = null;
            _lastFrameAt = DateTime.now();
            _framesInWindow++;
            _frameNotifier.value = frame;
          }
        },
        onError: (_) => _stopVideoStream(),
        onDone: () => _stopVideoStream(),
        cancelOnError: true,
      );
    } catch (_) {
      _stopVideoStream();
    }
  }

  Future<void> _fetchSingleFrame() async {
    if (!_connected || _useRelayMode) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/frame'));
      final res = await req.close();
      if (res.statusCode == 200) {
        final bytes = await res.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d));
        final data = bytes.takeBytes();
        if (data.isNotEmpty && mounted) {
          _lastFrameAt = DateTime.now();
          _framesInWindow++;
          _frameNotifier.value = data;
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
  }

  void _applyStatusMap(Map<String, dynamic> data) {
    if (!mounted) return;
    final audioNow = (data['audioActive'] as bool?) ?? false;
    final sr = (data['audioSampleRate'] as num?)?.toInt() ?? 16000;
    final room = (data['roomCode'] as String?) ?? '';
    if (room.isNotEmpty) {
      _roomCodeController.text = room;
      _savePref('last_room_code', room);
    }
    setState(() {
      _reachabilityOk = true;
      _castingOnTv = (data['casting'] as bool?) ?? false;
      _tvAudioActive = audioNow;
      _audioSampleRate = sr;
      _remoteControlReady = (data['remoteControlReady'] as bool?) ?? false;
      _locked = (data['locked'] as bool?) ?? false;
      _safetyScore = (data['safetyScore'] as num?)?.toInt() ?? 100;
      _eyeStrainRisk = (data['eyeStrainRisk'] as String?) ?? 'LOW';
      _timerRemainingSec = (data['timerRemainingSec'] as num?)?.toInt() ?? 0;
      _timerTotalSec = (data['timerTotalSec'] as num?)?.toInt() ?? 0;
      _deviceName = (data['deviceName'] as String?) ?? _deviceName;
    });
    if (!_useRelayMode && _audioEnabled && audioNow && !_audioStarted) {
      _startAudio();
    }
  }

  Future<void> _pollStatus() async {
    if (!_connected || _useRelayMode) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/status'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      _applyStatusMap(jsonDecode(body) as Map<String, dynamic>);
    } catch (_) {
      if (mounted && _reachabilityOk) setState(() => _reachabilityOk = false);
    } finally {
      client.close();
    }
  }

  Future<void> _sendCommand(String query, String label, {bool silent = false}) async {
    if (_useRelayMode) {
      if (_mqttRelay == null || !_mqttRelay!.isConnected) {
        if (!silent) _showSnack('Relay not connected');
        return;
      }
      _mqttRelay!.sendCommand(query);
      if (!silent) _showSnack(label);
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/command?$query'));
      final res = await req.close();
      await res.drain<void>();
      if (!mounted) return;
      if (!silent) {
        _showSnack(res.statusCode < 300 ? label : 'Failed (${res.statusCode})');
        _pollStatus();
      }
    } catch (_) {
      if (mounted && !silent) _showSnack('Not connected to TV');
    } finally {
      client.close();
    }
  }

  void _sendMessageText(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    _sendCommand('action=message&text=${Uri.encodeComponent(clean)}', 'Sent: $clean');
  }

  void _sendTapOnVideo(TapDownDetails details, BoxConstraints constraints) {
    if (!_connected) return;
    final nx = (details.localPosition.dx / constraints.maxWidth).clamp(0.01, 0.99);
    final ny = (details.localPosition.dy / constraints.maxHeight).clamp(0.01, 0.99);
    _sendCommand(
      'action=touch&x=${nx.toStringAsFixed(3)}&y=${ny.toStringAsFixed(3)}',
      'Tap',
      silent: true,
    );
  }

  void _handleMousePanUpdate(DragUpdateDetails details, Size padSize) {
    if (!_connected) return;
    _pendingMouseDx += details.delta.dx / padSize.width;
    _pendingMouseDy += details.delta.dy / padSize.height;
    final now = DateTime.now();
    if (now.difference(_lastMouseSend).inMilliseconds >= 55) {
      final dx = (_pendingMouseDx * 1.35).toStringAsFixed(4);
      final dy = (_pendingMouseDy * 1.35).toStringAsFixed(4);
      _pendingMouseDx = 0;
      _pendingMouseDy = 0;
      _lastMouseSend = now;
      _sendCommand('action=mouse_move&dx=$dx&dy=$dy', 'Move', silent: true);
    }
  }

  Future<void> _askGemini({String? customPrompt}) async {
    final apiKey = _geminiKeyController.text.trim();
    if (apiKey.isEmpty) {
      _showSnack('Enter Gemini API key first');
      return;
    }
    await _savePref('gemini_api_key', apiKey);
    setState(() {
      _geminiBusy = true;
      _geminiReply = 'Analyzing with $_geminiModel...';
    });

    final frame = _frameNotifier.value;
    final promptText = (customPrompt != null && customPrompt.trim().isNotEmpty)
        ? customPrompt.trim()
        : 'You are KidsTVGuard AI. Summarize what is on the TV screen in 2 sentences '
            '(Safety Score: $_safetyScore/100, Eye-Strain: $_eyeStrainRisk) and advise the parent.';

    final parts = <Map<String, dynamic>>[
      {'text': promptText},
      if (frame != null)
        {
          'inline_data': {
            'mime_type': 'image/jpeg',
            'data': base64Encode(frame),
          }
        },
    ];

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$_geminiModel:generateContent?key=$apiKey',
      );
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'contents': [
          {'parts': parts}
        ],
      }));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final json = jsonDecode(body) as Map<String, dynamic>;
      if (!mounted) return;
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final candidates = json['candidates'] as List<dynamic>?;
        final content = candidates?.firstOrNull?['content'] as Map<String, dynamic>?;
        final resParts = content?['parts'] as List<dynamic>?;
        final text = resParts?.map((p) => p['text'] ?? '').join('\n').trim() ?? 'No response.';
        setState(() => _geminiReply = text);
      } else {
        setState(() => _geminiReply = 'Gemini error: ${json['error']?['message'] ?? res.statusCode}');
      }
    } catch (e) {
      if (mounted) setState(() => _geminiReply = 'Error: $e');
    } finally {
      client.close();
      if (mounted) setState(() => _geminiBusy = false);
    }
  }

  Future<void> _openFullscreenStream() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
    if (!mounted) return;
    bool showControls = false;
    Timer? hideTimer;

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setFsState) {
            void reveal() {
              hideTimer?.cancel();
              setFsState(() => showControls = true);
              hideTimer = Timer(const Duration(seconds: 5), () {
                if (ctx.mounted) setFsState(() => showControls = false);
              });
            }

            return Scaffold(
              backgroundColor: Colors.black,
              body: GestureDetector(
                onVerticalDragEnd: (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (v < -150) {
                    reveal();
                  } else if (v > 150) {
                    hideTimer?.cancel();
                    setFsState(() => showControls = false);
                  }
                },
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: LayoutBuilder(
                        builder: (context, constraints) => GestureDetector(
                          onTapDown: (d) => _sendTapOnVideo(d, constraints),
                          child: ValueListenableBuilder<Uint8List?>(
                            valueListenable: _frameNotifier,
                            builder: (_, bytes, _) {
                              if (bytes == null) {
                                return const Center(
                                  child: Text('Waiting for live TV frames...'),
                                );
                              }
                              return Image.memory(
                                bytes,
                                gaplessPlayback: true,
                                fit: BoxFit.contain,
                                width: double.infinity,
                                height: double.infinity,
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 44,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onVerticalDragEnd: (d) {
                          if ((d.primaryVelocity ?? 0) < -80) reveal();
                        },
                      ),
                    ),
                    if (showControls)
                      Positioned(
                        bottom: 18,
                        left: 16,
                        right: 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xCC0F172A),
                            borderRadius: BorderRadius.circular(28),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '$_deviceName • Tap screen to control',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                onPressed: () {
                                  _toggleAudio();
                                  reveal();
                                },
                                icon: Icon(_audioEnabled ? Icons.volume_up : Icons.volume_off),
                              ),
                              IconButton(
                                onPressed: () {
                                  _sendCommand('action=key&code=back', 'Back', silent: true);
                                  reveal();
                                },
                                icon: const Icon(Icons.arrow_back),
                              ),
                              IconButton(
                                onPressed: () {
                                  _sendCommand('action=key&code=home', 'Home', silent: true);
                                  reveal();
                                },
                                icon: const Icon(Icons.home),
                              ),
                              IconButton(
                                onPressed: () {
                                  hideTimer?.cancel();
                                  Navigator.pop(ctx);
                                },
                                icon: const Icon(Icons.fullscreen_exit),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
    hideTimer?.cancel();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  }

  String _formatDuration(int totalSeconds) {
    final mins = totalSeconds ~/ 60;
    final secs = totalSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}m ${secs.toString().padLeft(2, '0')}s';
  }

  @override
  void dispose() {
    _disconnect(silent: true, updateUi: false);
    _frameNotifier.dispose();
    _urlController.dispose();
    _roomCodeController.dispose();
    _messageController.dispose();
    _geminiKeyController.dispose();
    _geminiPromptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final timerLabel = _timerRemainingSec > 0
        ? '${_formatDuration(_timerRemainingSec)} left'
        : (_locked ? 'LOCKED' : 'No timer');
    final progress = (_timerTotalSec > 0 && _timerRemainingSec > 0)
        ? (_timerRemainingSec / _timerTotalSec).clamp(0.0, 1.0)
        : 0.0;

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.tv_rounded, color: Color(0xFF38BDF8), size: 26),
                  SizedBox(width: 8),
                  Text(
                    'KidsTVGuard',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: false,
                      icon: Icon(Icons.wifi, size: 16),
                      label: Text('Home Wi-Fi', style: TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment(
                      value: true,
                      icon: Icon(Icons.cloud_done, size: 16),
                      label: Text('Any Network (Room Code)', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                  selected: {_useRelayMode},
                  onSelectionChanged: (s) => setState(() => _useRelayMode = s.first),
                ),
              ),
              const SizedBox(height: 10),
              if (_useRelayMode)
                TextField(
                  controller: _roomCodeController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFF1E293B),
                    hintText: 'Enter 6-digit Room Code from TV',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _urlController,
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: const Color(0xFF1E293B),
                          hintText: 'http://<TV-IP>:8080',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: _scanning ? null : _scanWifiForTvs,
                      icon: const Icon(Icons.wifi_find, size: 18),
                      label: Text(_scanning ? '...' : 'Scan'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF334155)),
                    ),
                  ],
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _connect,
                      icon: const Icon(Icons.play_arrow),
                      label: Text(_connected ? 'Reconnect' : 'Connect Live'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _connected ? () => _disconnect() : null,
                      icon: const Icon(Icons.link_off),
                      label: const Text('Disconnect'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF475569)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              // Live TV Video + Audio Preview
              Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _locked
                        ? const Color(0xFFEF4444)
                        : (_reachabilityOk ? const Color(0xFF0284C7) : const Color(0xFF334155)),
                  ),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(
                        children: [
                          Icon(
                            Icons.circle,
                            size: 9,
                            color: _reachabilityOk
                                ? (_castingOnTv ? const Color(0xFF22C55E) : const Color(0xFFF59E0B))
                                : const Color(0xFF64748B),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              !_connected
                                  ? 'TV Screen (Disconnected)'
                                  : (_reachabilityOk
                                      ? '$_deviceName • $_fps FPS • ${_tvAudioActive && _audioEnabled ? 'Audio ON' : 'Audio OFF'}'
                                      : 'Connecting...'),
                              style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                            ),
                          ),
                          PopupMenuButton<String>(
                            tooltip: 'Stream Quality',
                            initialValue: _streamQuality,
                            icon: const Icon(Icons.settings, size: 19),
                            onSelected: (q) => setState(() => _streamQuality = q),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'Auto', child: Text('Auto')),
                              PopupMenuItem(value: '360p', child: Text('360p (Data Saver)')),
                              PopupMenuItem(value: '480p', child: Text('480p (Standard)')),
                              PopupMenuItem(value: '720p', child: Text('720p (HD)')),
                            ],
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '50 Premium Features',
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(builder: (_) => const PremiumFeaturesPage()),
                              );
                            },
                            icon: const Icon(Icons.auto_awesome, size: 20, color: Color(0xFFFBBF24)),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: _toggleAudio,
                            icon: Icon(
                              _audioEnabled ? Icons.volume_up : Icons.volume_off,
                              size: 20,
                            ),
                          ),
                          if (_connected)
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: _openFullscreenStream,
                              icon: const Icon(Icons.fullscreen, size: 22),
                            ),
                        ],
                      ),
                    ),
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(13)),
                        child: LayoutBuilder(
                          builder: (context, constraints) => GestureDetector(
                            onTapDown: (d) => _sendTapOnVideo(d, constraints),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ValueListenableBuilder<Uint8List?>(
                                  valueListenable: _frameNotifier,
                                  builder: (_, bytes, _) {
                                    if (bytes != null) {
                                      return Image.memory(
                                        bytes,
                                        gaplessPlayback: true,
                                        fit: BoxFit.contain,
                                      );
                                    }
                                    return Center(
                                      child: Text(
                                        _connected
                                            ? (_castingOnTv
                                                ? 'Loading live TV frames...'
                                                : 'TV connected — tap Start Cast on TV or Request below')
                                            : 'Tap Connect Live to mirror TV',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
                                      ),
                                    );
                                  },
                                ),
                                if (_connected && !_castingOnTv)
                                  Positioned(
                                    bottom: 10,
                                    left: 12,
                                    right: 12,
                                    child: Center(
                                      child: ElevatedButton.icon(
                                        onPressed: () => _sendCommand(
                                          'action=request_cast',
                                          'Cast requested on TV',
                                        ),
                                        icon: const Icon(Icons.cast_connected, size: 18),
                                        label: const Text('Tap to Request TV Cast'),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: const Color(0xFF0284C7),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Timer & Lock
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Timer: $timerLabel  •  AI Safety: $_safetyScore/100 ($_eyeStrainRisk)',
                      style: const TextStyle(color: Color(0xFFFBBF24), fontWeight: FontWeight.w600),
                    ),
                    if (_timerRemainingSec > 0) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: progress,
                        minHeight: 6,
                        backgroundColor: const Color(0xFF0F172A),
                        valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFFBBF24)),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ElevatedButton(
                          onPressed: () => _sendCommand('action=timer&minutes=15', '15m timer'),
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                          child: const Text('15m'),
                        ),
                        ElevatedButton(
                          onPressed: () => _sendCommand('action=timer&minutes=30', '30m timer'),
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                          child: const Text('30m'),
                        ),
                        ElevatedButton(
                          onPressed: () => _sendCommand('action=timer&minutes=60', '60m timer'),
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                          child: const Text('60m'),
                        ),
                        ElevatedButton(
                          onPressed: () => _sendCommand('action=cancel_timer', 'Timer cleared'),
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF475569)),
                          child: const Text('Clear'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () => _sendCommand('action=stop', 'TV Locked'),
                            icon: const Icon(Icons.lock),
                            label: const Text('Lock TV'),
                            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: () => _sendCommand('action=start', 'TV Unlocked'),
                            icon: const Icon(Icons.lock_open),
                            label: const Text('Unlock TV'),
                            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Remote Control (Touch / Mouse)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _mouseMode ? 'Remote: Mouse' : 'Remote: Touch',
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('Touch', style: TextStyle(fontSize: 11))),
                            ButtonSegment(value: true, label: Text('Mouse', style: TextStyle(fontSize: 11))),
                          ],
                          selected: {_mouseMode},
                          onSelectionChanged: (s) => setState(() => _mouseMode = s.first),
                        ),
                      ],
                    ),
                    if (_connected && !_remoteControlReady) ...[
                      const SizedBox(height: 4),
                      const Text(
                        'Enable Touch/Mouse on TV Client to inject clicks.',
                        style: TextStyle(fontSize: 11, color: Color(0xFFFBBF24)),
                      ),
                    ],
                    const SizedBox(height: 8),
                    LayoutBuilder(
                      builder: (ctx, box) {
                        final padSize = Size(box.maxWidth, 100);
                        return GestureDetector(
                          onTap: () => _sendCommand(
                            _mouseMode ? 'action=mouse_click' : 'action=touch&x=0.5&y=0.5',
                            'Tap',
                            silent: true,
                          ),
                          onPanUpdate: _mouseMode ? (d) => _handleMousePanUpdate(d, padSize) : null,
                          child: Container(
                            width: double.infinity,
                            height: 100,
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: const Color(0xFF334155)),
                            ),
                            child: Center(
                              child: Text(
                                _mouseMode
                                    ? 'Drag to move TV pointer • Tap to Click'
                                    : 'Tap TV video above or here to select',
                                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (_mouseMode)
                          ElevatedButton(
                            onPressed: () => _sendCommand('action=mouse_click', 'Click'),
                            child: const Text('Click'),
                          ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=back', 'Back', silent: true),
                          child: const Text('Back'),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=home', 'Home', silent: true),
                          child: const Text('Home'),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=vol_down', 'Vol-', silent: true),
                          child: const Text('Vol-'),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=vol_up', 'Vol+', silent: true),
                          child: const Text('Vol+'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Messages
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _messageController,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: const Color(0xFF1E293B),
                        hintText: 'Message for TV screen...',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () {
                      _sendMessageText(_messageController.text);
                      _messageController.clear();
                    },
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
                    child: const Text('Send'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in const [
                    'Eye break! 5 min.',
                    'Dinner is ready!',
                    '5 minutes left!',
                    'Bedtime soon!',
                  ])
                    ElevatedButton(
                      onPressed: () => _sendMessageText(preset),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF334155)),
                      child: Text(preset, style: const TextStyle(fontSize: 11)),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              // Gemini AI Agent
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF6366F1)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.auto_awesome, color: Color(0xFFA5B4FC), size: 20),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Gemini AI Agent',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                        ),
                        DropdownButton<String>(
                          value: _geminiModel,
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(value: 'gemini-2.5-flash', child: Text('2.5-flash', style: TextStyle(fontSize: 12))),
                            DropdownMenuItem(value: 'gemini-2.0-flash', child: Text('2.0-flash', style: TextStyle(fontSize: 12))),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _geminiModel = v);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _geminiKeyController,
                            obscureText: true,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              hintText: 'Gemini API Key (AIza...)',
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            _savePref('gemini_api_key', _geminiKeyController.text.trim());
                            _showSnack('API key saved');
                          },
                          child: const Text('Save'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _geminiPromptController,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: const Color(0xFF0F172A),
                              hintText: 'Ask Gemini about TV...',
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: _geminiBusy
                              ? null
                              : () {
                                  final p = _geminiPromptController.text;
                                  _askGemini(customPrompt: p.isEmpty ? null : p);
                                },
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF6366F1)),
                          child: Text(_geminiBusy ? '...' : 'Analyze'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(_geminiReply, style: const TextStyle(fontSize: 12, color: Color(0xFFE2E8F0))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
