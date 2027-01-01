import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'mqtt_relay.dart';
import 'webrtc_viewer.dart';

void main() {
  runApp(const KidsTvGuardPhoneApp());
}

class KidsTvGuardPhoneApp extends StatelessWidget {
  const KidsTvGuardPhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KidsTVGuard Pro',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF050816),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF38BDF8),
          secondary: Color(0xFF22C55E),
        ),
      ),
      home: const PhoneViewerHomePage(),
    );
  }
}

class GlowBubbleButton extends StatefulWidget {
  const GlowBubbleButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.glowColor = const Color(0xFF38BDF8),
    this.backgroundColor = const Color(0xFF0284C7),
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    this.compact = false,
  });

  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;
  final Color glowColor;
  final Color backgroundColor;
  final EdgeInsetsGeometry padding;
  final bool compact;

  @override
  State<GlowBubbleButton> createState() => _GlowBubbleButtonState();
}

class _GlowBubbleButtonState extends State<GlowBubbleButton> {
  bool _focused = false;
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final activeGlow = enabled && (_focused || _pressed || _hovered);
    final scale = _pressed ? 0.93 : (_focused ? 1.04 : 1.0);
    final baseColor = enabled ? widget.backgroundColor : const Color(0xFF334155);

    return AnimatedScale(
      scale: scale,
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutBack,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              baseColor.withValues(alpha: enabled ? 0.95 : 0.45),
              Color.lerp(baseColor, Colors.black, 0.28)!.withValues(alpha: enabled ? 0.95 : 0.45),
            ],
          ),
          border: Border.all(
            color: activeGlow
                ? widget.glowColor
                : Colors.white.withValues(alpha: enabled ? 0.16 : 0.05),
            width: _focused ? 2.0 : 1.1,
          ),
          boxShadow: [
            if (activeGlow)
              BoxShadow(
                color: widget.glowColor.withValues(alpha: _pressed ? 0.72 : 0.48),
                blurRadius: _pressed ? 22 : 16,
                spreadRadius: _pressed ? 2.2 : 1.0,
              ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: enabled
                ? () {
                    HapticFeedback.lightImpact();
                    widget.onPressed!();
                  }
                : null,
            onFocusChange: (f) => setState(() => _focused = f),
            onHover: (h) => setState(() => _hovered = h),
            onHighlightChanged: (p) => setState(() => _pressed = p),
            borderRadius: BorderRadius.circular(14),
            splashColor: widget.glowColor.withValues(alpha: 0.45),
            highlightColor: Colors.white.withValues(alpha: 0.18),
            child: Padding(
              padding: widget.padding,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (widget.icon != null) ...[
                    Icon(
                      widget.icon,
                      size: widget.compact ? 16 : 18,
                      color: enabled ? Colors.white : const Color(0xFF94A3B8),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      widget.label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: widget.compact ? 12 : 13,
                        fontWeight: FontWeight.w600,
                        color: enabled ? Colors.white : const Color(0xFF94A3B8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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

class SavedTvConnection {
  SavedTvConnection({
    required this.name,
    required this.url,
    required this.roomCode,
    required this.useRelay,
  });

  final String name;
  final String url;
  final String roomCode;
  final bool useRelay;

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        'roomCode': roomCode,
        'useRelay': useRelay,
      };

  static SavedTvConnection fromJson(Map<String, dynamic> json) => SavedTvConnection(
        name: (json['name'] as String?) ?? 'Android TV',
        url: (json['url'] as String?) ?? '',
        roomCode: (json['roomCode'] as String?) ?? '',
        useRelay: (json['useRelay'] as bool?) ?? false,
      );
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
  WebRtcViewer? _webRtcViewer;
  bool _webRtcConnected = false;

  bool _streamActive = false;
  bool _useRelayMode = false;
  bool _connected = false;
  bool _reachabilityOk = false;
  bool _scanning = false;
  bool _audioEnabled = true;
  bool _audioStarted = false;
  bool _tvAudioActive = false;
  String _tvAudioError = '';
  double _audioGain = 1.3;
  bool _castingOnTv = false;
  bool _remoteControlReady = false;
  bool _locked = false;
  bool _mouseMode = false;
  bool _nightFilter = false;
  bool _persistentCast = true;
  bool _autoConnectOnLaunch = false;
  bool _rememberGeminiKey = true;
  bool _geminiAutoAction = false;
  String _qualityLevel = 'medium';

  int _safetyScore = 100;
  int _timerRemainingSec = 0;
  int _timerTotalSec = 0;
  int _fps = 0;
  int _framesInWindow = 0;
  int _audioSampleRate = 16000;

  String _deviceName = 'Android TV';
  String _eyeStrainRisk = 'LOW';
  String _geminiModel = 'gemini-3.6-flash';
  bool _geminiBusy = false;
  String _geminiReply = 'Enter Gemini API key, tap Save or Remember, then Analyze.';

  final List<DiscoveredTv> _discoveredTvs = <DiscoveredTv>[];
  final List<SavedTvConnection> _savedTvs = <SavedTvConnection>[];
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
      final rememberStr = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'remember_gemini_key'});
      final savedKey = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'gemini_api_key'});
      final savedModel = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'gemini_model'});
      final savedUrl = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_tv_url'});
      final savedRoom = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_room_code'});
      final savedRelay = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_use_relay'});
      final savedAuto = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'auto_connect'});
      final savedPersist = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'persistent_cast'});
      final savedTvsRaw = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'saved_tvs_json'});
      if (!mounted) return;
      setState(() {
        _rememberGeminiKey = rememberStr != 'false';
        if (_rememberGeminiKey && savedKey != null && savedKey.isNotEmpty) {
          _geminiKeyController.text = savedKey;
        }
        if (savedModel != null &&
            const ['gemini-3.6-flash', 'gemini-3.6-pro', 'gemini-2.5-flash', 'gemini-2.5-pro']
                .contains(savedModel)) {
          _geminiModel = savedModel;
        }
        if (savedUrl != null && savedUrl.isNotEmpty) _urlController.text = savedUrl;
        if (savedRoom != null && savedRoom.isNotEmpty) _roomCodeController.text = savedRoom;
        _useRelayMode = savedRelay == 'true';
        _autoConnectOnLaunch = savedAuto == 'true';
        _persistentCast = savedPersist != 'false';
        if (savedTvsRaw != null && savedTvsRaw.isNotEmpty) {
          try {
            final list = jsonDecode(savedTvsRaw) as List<dynamic>;
            _savedTvs
              ..clear()
              ..addAll(list.map((e) => SavedTvConnection.fromJson(e as Map<String, dynamic>)));
          } catch (_) {}
        }
      });
      if (_autoConnectOnLaunch) {
        _connect();
      }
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

  Future<void> _saveCurrentConnection() async {
    final url = _baseUrl;
    final room = _roomCodeController.text.trim();
    if (!_useRelayMode && url.isEmpty) {
      _showSnack('Enter TV URL first');
      return;
    }
    if (_useRelayMode && room.length < 4) {
      _showSnack('Enter Room Code first');
      return;
    }
    final entry = SavedTvConnection(
      name: _deviceName.isNotEmpty ? _deviceName : 'Android TV',
      url: url,
      roomCode: room,
      useRelay: _useRelayMode,
    );
    setState(() {
      _savedTvs.removeWhere((t) =>
          (t.useRelay && t.roomCode == entry.roomCode && entry.roomCode.isNotEmpty) ||
          (!t.useRelay && t.url == entry.url && entry.url.isNotEmpty));
      _savedTvs.insert(0, entry);
      if (_savedTvs.length > 6) _savedTvs.removeLast();
    });
    await _savePref(
      'saved_tvs_json',
      jsonEncode(_savedTvs.map((e) => e.toJson()).toList()),
    );
    _showSnack('Saved "${entry.name}" connection');
  }

  Future<void> _deleteSavedConnection(int index) async {
    setState(() => _savedTvs.removeAt(index));
    await _savePref(
      'saved_tvs_json',
      jsonEncode(_savedTvs.map((e) => e.toJson()).toList()),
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
    _savePref('last_use_relay', _useRelayMode.toString());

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

      _webRtcViewer?.dispose();
      _webRtcViewer = WebRtcViewer(
        sendSignal: (subtopic, jsonPayload) {
          _mqttRelay?.sendWebRtcSignal(subtopic, jsonPayload);
        },
        onStateChanged: (live) {
          if (mounted) {
            setState(() => _webRtcConnected = live);
          }
        },
      );
      _webRtcViewer!.initialize();

      _mqttRelay = PhoneMqttRelay(
        roomCode: code,
        onFrame: (jpeg) {
          if (!_connected) return;
          _lastFrameAt = DateTime.now();
          _framesInWindow++;
          _frameNotifier.value = jpeg;
        },
        onAudio: (pcm) {
          if (!_connected || !_audioEnabled || !_audioStarted) return;
          _nativeChannel.invokeMethod('writePcmFeed', {'pcm': pcm});
        },
        onStatusJson: (jsonStr) {
          try {
            _applyStatusMap(jsonDecode(jsonStr) as Map<String, dynamic>);
          } catch (_) {}
        },
        onStateChanged: (ok, _) {
          if (mounted) setState(() => _reachabilityOk = ok);
          if (ok) {
            _webRtcViewer?.requestStream();
          }
        },
        onWebRtcSignal: (kind, jsonPayload) {
          _webRtcViewer?.handleSignal(kind, jsonPayload);
        },
      )..start();
      if (_audioEnabled) _startAudio();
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
    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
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
        if (_audioEnabled && _tvAudioActive) {
          try {
            final playing = await _nativeChannel.invokeMethod<bool>('isAudioPlaying') ?? false;
            if (!playing) {
              _audioStarted = false;
              _startAudio();
            }
          } catch (_) {}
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
    _webRtcViewer?.dispose();
    _webRtcViewer = null;
    _webRtcConnected = false;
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
      if (_useRelayMode) {
        await _nativeChannel.invokeMethod('startPcmFeed', {
          'sampleRate': _audioSampleRate,
          'gain': _audioGain,
        });
      } else {
        await _nativeChannel.invokeMethod('startAudio', {
          'url': '$_baseUrl/audio',
          'sampleRate': _audioSampleRate,
          'gain': _audioGain,
        });
      }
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
      _tvAudioError = (data['audioError'] as String?) ?? '';
      _audioSampleRate = sr;
      _remoteControlReady = (data['remoteControlReady'] as bool?) ?? false;
      _locked = (data['locked'] as bool?) ?? false;
      _nightFilter = (data['nightFilter'] as bool?) ?? _nightFilter;
      _persistentCast = (data['persistentCast'] as bool?) ?? _persistentCast;
      _qualityLevel = (data['quality'] as String?) ?? _qualityLevel;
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

  Future<void> _confirmPowerOffTv() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: const Text('Turn Off Android TV Box?'),
        content: const Text(
          'This will send a real-time power-off / shutdown command to the TV box. '
          'Make sure Touch/Mouse Accessibility is enabled on the TV.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
            child: const Text('Turn Off Now'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _sendCommand('action=key&code=power_off', 'Power Off sent to TV Box');
    }
  }

  void _showZeroPromptGuide() {
    const adbCmd = 'adb shell appops set com.kidstvguard.flutter.tv_client PROJECT_MEDIA allow';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF0F172A),
        title: const Text('Stop Repeated "Start Now" Prompts'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '1. Persistent Cast is ON: Once you tap "Start now" on the TV, KidsTVGuard keeps the cast session alive so reconnecting from your phone will NOT ask again.\n\n'
              '2. Enable Touch/Mouse Accessibility on the TV so KidsTVGuard can auto-confirm the prompt when needed.\n\n'
              '3. For zero prompts even after TV reboot, run this one-time ADB command:',
              style: TextStyle(fontSize: 13, color: Color(0xFFCBD5E1)),
            ),
            SizedBox(height: 10),
            SelectableText(
              adbCmd,
              style: TextStyle(
                fontSize: 12,
                fontFamily: 'monospace',
                color: Color(0xFF38BDF8),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(const ClipboardData(text: adbCmd));
              Navigator.pop(ctx);
              _showSnack('ADB command copied');
            },
            child: const Text('Copy ADB Command'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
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
    if (_rememberGeminiKey) {
      await _savePref('gemini_api_key', apiKey);
      await _savePref('gemini_model', _geminiModel);
    }
    setState(() {
      _geminiBusy = true;
      _geminiReply = 'Analyzing with $_geminiModel Android Agent...';
    });

    final frame = _frameNotifier.value;
    final baseContext = 'You are KidsTVGuard Gemini 3.6 Android TV Agent. '
        'TV state: Safety=$_safetyScore/100, Eye-Strain=$_eyeStrainRisk, '
        'TimerRemaining=${_timerRemainingSec}s, Locked=$_locked.';
    final actionHint = _geminiAutoAction
        ? ' If unsafe for kids, include [ACTION:LOCK] or [ACTION:TIMER:15] or [ACTION:MESSAGE:Take a break] on a new line.'
        : '';
    final promptText = (customPrompt != null && customPrompt.trim().isNotEmpty)
        ? '$baseContext$actionHint\nParent request: ${customPrompt.trim()}'
        : '$baseContext$actionHint\nSummarize what is on the TV screen in 2 sentences and advise the parent.';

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

    Future<(int, Map<String, dynamic>)> callModel(String model) async {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      try {
        final uri = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$apiKey',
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
        return (res.statusCode, jsonDecode(body) as Map<String, dynamic>);
      } finally {
        client.close();
      }
    }

    try {
      var usedModel = _geminiModel;
      var (statusCode, json) = await callModel(usedModel);
      if (statusCode == 404 && usedModel.startsWith('gemini-3.6')) {
        usedModel = 'gemini-2.5-flash';
        final fallback = await callModel(usedModel);
        statusCode = fallback.$1;
        json = fallback.$2;
      }
      if (!mounted) return;
      if (statusCode >= 200 && statusCode < 300) {
        final candidates = json['candidates'] as List<dynamic>?;
        final content = candidates?.firstOrNull?['content'] as Map<String, dynamic>?;
        final resParts = content?['parts'] as List<dynamic>?;
        final text = resParts?.map((p) => p['text'] ?? '').join('\n').trim() ?? 'No response.';
        if (_geminiAutoAction) {
          if (text.contains('[ACTION:LOCK]')) {
            _sendCommand('action=stop', 'Gemini Agent locked TV');
          } else if (text.contains('[ACTION:TIMER:15]')) {
            _sendCommand('action=timer&minutes=15', 'Gemini Agent set 15m timer');
          }
          final msgMatch = RegExp(r'\[ACTION:MESSAGE:([^\]]+)\]').firstMatch(text);
          if (msgMatch != null) {
            _sendMessageText(msgMatch.group(1) ?? '');
          }
        }
        final note = usedModel != _geminiModel ? ' (fallback: $usedModel)' : '';
        setState(() => _geminiReply = '$text$note');
      } else {
        setState(() => _geminiReply = 'Gemini error: ${json['error']?['message'] ?? statusCode}');
      }
    } catch (e) {
      if (mounted) setState(() => _geminiReply = 'Error: $e');
    } finally {
      if (mounted) setState(() => _geminiBusy = false);
    }
  }

  Future<void> _voiceAskGemini() async {
    try {
      final spoken = await _nativeChannel.invokeMethod<String>('startVoiceCommand');
      if (spoken != null && spoken.trim().isNotEmpty && mounted) {
        _geminiPromptController.text = spoken.trim();
        await _askGemini(customPrompt: spoken.trim());
      }
    } catch (_) {}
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
                          child: _webRtcConnected && _webRtcViewer != null
                              ? RTCVideoView(
                                  _webRtcViewer!.renderer,
                                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                                )
                              : ValueListenableBuilder<Uint8List?>(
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
                            border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.4)),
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

  Widget _premiumCard({required Widget child, Color borderColor = const Color(0xFF1E293B)}) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A).withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: borderColor.withValues(alpha: 0.14),
            blurRadius: 16,
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: child,
        ),
      ),
    );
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
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF050816), Color(0xFF0F172A), Color(0xFF0B132B)],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: const Color(0xFF38BDF8).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.45)),
                      ),
                      child: const Icon(Icons.tv_rounded, color: Color(0xFF38BDF8), size: 22),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'KidsTVGuard Pro',
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            'Premium Parent Monitor & AI Agent',
                            style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: (_reachabilityOk ? const Color(0xFF22C55E) : const Color(0xFF334155))
                            .withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _reachabilityOk ? const Color(0xFF22C55E) : const Color(0xFF475569),
                        ),
                      ),
                      child: Text(
                        _reachabilityOk ? 'LIVE' : (_connected ? 'CONNECTING' : 'OFFLINE'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: _reachabilityOk ? const Color(0xFF4ADE80) : const Color(0xFF94A3B8),
                        ),
                      ),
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
                        borderRadius: BorderRadius.circular(12),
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
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GlowBubbleButton(
                        onPressed: _scanning ? null : _scanWifiForTvs,
                        icon: Icons.wifi_find,
                        label: _scanning ? '...' : 'Scan',
                        backgroundColor: const Color(0xFF334155),
                        glowColor: const Color(0xFF38BDF8),
                        compact: true,
                      ),
                    ],
                  ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: GlowBubbleButton(
                        onPressed: _connect,
                        icon: Icons.play_arrow_rounded,
                        label: _connected ? 'Reconnect' : 'Connect Live',
                        backgroundColor: const Color(0xFF0284C7),
                        glowColor: const Color(0xFF38BDF8),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GlowBubbleButton(
                      onPressed: _saveCurrentConnection,
                      icon: Icons.bookmark_add_rounded,
                      label: 'Save',
                      backgroundColor: const Color(0xFF0F766E),
                      glowColor: const Color(0xFF2DD4BF),
                    ),
                    const SizedBox(width: 8),
                    GlowBubbleButton(
                      onPressed: _connected ? () => _disconnect() : null,
                      icon: Icons.link_off,
                      label: 'Stop',
                      backgroundColor: const Color(0xFF475569),
                      glowColor: const Color(0xFF94A3B8),
                    ),
                  ],
                ),
                if (_savedTvs.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < _savedTvs.length; i++)
                        InputChip(
                          avatar: Icon(
                            _savedTvs[i].useRelay ? Icons.cloud_done : Icons.wifi,
                            size: 15,
                            color: const Color(0xFF38BDF8),
                          ),
                          label: Text(
                            _savedTvs[i].useRelay
                                ? '${_savedTvs[i].name} (${_savedTvs[i].roomCode})'
                                : '${_savedTvs[i].name} (${_savedTvs[i].url.replaceFirst('http://', '')})',
                            style: const TextStyle(fontSize: 11),
                          ),
                          onPressed: () {
                            setState(() {
                              _useRelayMode = _savedTvs[i].useRelay;
                              if (_savedTvs[i].url.isNotEmpty) {
                                _urlController.text = _savedTvs[i].url;
                              }
                              if (_savedTvs[i].roomCode.isNotEmpty) {
                                _roomCodeController.text = _savedTvs[i].roomCode;
                              }
                            });
                            _connect();
                          },
                          onDeleted: () => _deleteSavedConnection(i),
                          backgroundColor: const Color(0xFF1E293B),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                // Live TV Video + Audio Preview
                Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: _locked
                          ? const Color(0xFFEF4444)
                          : (_reachabilityOk ? const Color(0xFF38BDF8) : const Color(0xFF334155)),
                      width: 1.4,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: (_reachabilityOk ? const Color(0xFF0284C7) : Colors.black)
                            .withValues(alpha: 0.28),
                        blurRadius: 18,
                      ),
                    ],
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
                                        ? '$_deviceName • $_fps FPS • ${_tvAudioActive && _audioEnabled ? 'Audio ON' : (_tvAudioError.isNotEmpty ? _tvAudioError : 'Audio OFF')}'
                                        : 'Connecting...'),
                                style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: _toggleAudio,
                              icon: Icon(
                                _audioEnabled ? Icons.volume_up : Icons.volume_off,
                                size: 20,
                                color: _audioEnabled ? const Color(0xFF38BDF8) : const Color(0xFF64748B),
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
                          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(15)),
                          child: LayoutBuilder(
                            builder: (context, constraints) => GestureDetector(
                              onTapDown: (d) => _sendTapOnVideo(d, constraints),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  _webRtcConnected && _webRtcViewer != null
                                      ? RTCVideoView(
                                          _webRtcViewer!.renderer,
                                          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                                        )
                                      : ValueListenableBuilder<Uint8List?>(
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
                                        child: GlowBubbleButton(
                                          onPressed: () => _sendCommand(
                                            'action=request_cast',
                                            'Cast requested on TV',
                                          ),
                                          icon: Icons.cast_connected,
                                          label: 'Tap to Request TV Cast',
                                          backgroundColor: const Color(0xFF0284C7),
                                          glowColor: const Color(0xFF38BDF8),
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
                // Timer, Lock & Real-Time Turn Off Box
                _premiumCard(
                  borderColor: _locked ? const Color(0xFFEF4444) : const Color(0xFF334155),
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
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=timer&minutes=15', '15m timer'),
                            backgroundColor: const Color(0xFFD97706),
                            glowColor: const Color(0xFFFBBF24),
                            label: '15m',
                            compact: true,
                          ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=timer&minutes=30', '30m timer'),
                            backgroundColor: const Color(0xFFD97706),
                            glowColor: const Color(0xFFFBBF24),
                            label: '30m',
                            compact: true,
                          ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=timer&minutes=60', '60m timer'),
                            backgroundColor: const Color(0xFFD97706),
                            glowColor: const Color(0xFFFBBF24),
                            label: '60m',
                            compact: true,
                          ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=cancel_timer', 'Timer cleared'),
                            backgroundColor: const Color(0xFF475569),
                            glowColor: const Color(0xFF94A3B8),
                            label: 'Clear',
                            compact: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: GlowBubbleButton(
                              onPressed: () => _sendCommand('action=stop', 'TV Locked'),
                              icon: Icons.lock,
                              label: 'Lock TV',
                              backgroundColor: const Color(0xFFDC2626),
                              glowColor: const Color(0xFFF87171),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: GlowBubbleButton(
                              onPressed: () => _sendCommand('action=start', 'TV Unlocked'),
                              icon: Icons.lock_open,
                              label: 'Unlock TV',
                              backgroundColor: const Color(0xFF16A34A),
                              glowColor: const Color(0xFF4ADE80),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: GlowBubbleButton(
                              onPressed: () => _sendCommand('action=key&code=sleep', 'Sleep screen sent'),
                              icon: Icons.bedtime_rounded,
                              label: 'Sleep Screen',
                              backgroundColor: const Color(0xFF334155),
                              glowColor: const Color(0xFF818CF8),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: GlowBubbleButton(
                              onPressed: _confirmPowerOffTv,
                              icon: Icons.power_settings_new_rounded,
                              label: 'Turn Off Box',
                              backgroundColor: const Color(0xFF991B1B),
                              glowColor: const Color(0xFFEF4444),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Advanced Premium Options
                _premiumCard(
                  borderColor: const Color(0xFF0284C7).withValues(alpha: 0.55),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.workspace_premium_rounded, color: Color(0xFFFBBF24), size: 20),
                          SizedBox(width: 8),
                          Text(
                            'Premium Controls & Cast Persistence',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const Text('Quality:', style: TextStyle(fontSize: 12, color: Color(0xFFCBD5E1))),
                          const SizedBox(width: 8),
                          for (final q in const ['low', 'medium', 'high']) ...[
                            GlowBubbleButton(
                              onPressed: () {
                                setState(() => _qualityLevel = q);
                                _sendCommand('action=quality&level=$q', 'Quality: ${q.toUpperCase()}');
                              },
                              label: q == 'high' ? 'HD 720p' : q.toUpperCase(),
                              backgroundColor: _qualityLevel == q
                                  ? const Color(0xFF0284C7)
                                  : const Color(0xFF1E293B),
                              glowColor: const Color(0xFF38BDF8),
                              compact: true,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            'Audio Boost: ${_audioGain.toStringAsFixed(1)}x',
                            style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                          ),
                          Expanded(
                            child: Slider(
                              value: _audioGain,
                              min: 1.0,
                              max: 2.5,
                              divisions: 6,
                              onChanged: (v) {
                                setState(() => _audioGain = v);
                                _nativeChannel.invokeMethod('setAudioGain', {'gain': v});
                              },
                            ),
                          ),
                        ],
                      ),
                      SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Night / Eye-Care Filter on TV', style: TextStyle(fontSize: 13)),
                        value: _nightFilter,
                        onChanged: (v) {
                          setState(() => _nightFilter = v);
                          _sendCommand(
                            'action=night_filter&enabled=${v ? 1 : 0}',
                            v ? 'Night filter ON' : 'Night filter OFF',
                          );
                        },
                      ),
                      SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Auto-Connect Saved TV on Launch', style: TextStyle(fontSize: 13)),
                        value: _autoConnectOnLaunch,
                        onChanged: (v) {
                          setState(() => _autoConnectOnLaunch = v);
                          _savePref('auto_connect', v.toString());
                        },
                      ),
                      SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Persistent Cast (Avoid Repeated "Start Now")',
                          style: TextStyle(fontSize: 13),
                        ),
                        subtitle: const Text(
                          'Keeps TV session alive + auto-confirms when Accessibility is ON',
                          style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                        ),
                        value: _persistentCast,
                        onChanged: (v) {
                          setState(() => _persistentCast = v);
                          _savePref('persistent_cast', v.toString());
                          _sendCommand(
                            'action=set_persistent_cast&enabled=${v ? 1 : 0}',
                            v ? 'Persistent Cast ON' : 'Persistent Cast OFF',
                          );
                        },
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _showZeroPromptGuide,
                          icon: const Icon(Icons.terminal, size: 16),
                          label: const Text(
                            'Zero-Prompt ADB Setup Guide',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // Remote Control (Touch / Mouse)
                _premiumCard(
                  borderColor: const Color(0xFF334155),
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
                          final padSize = Size(box.maxWidth, 96);
                          return GestureDetector(
                            onTap: () => _sendCommand(
                              _mouseMode ? 'action=mouse_click' : 'action=touch&x=0.5&y=0.5',
                              'Tap',
                              silent: true,
                            ),
                            onPanUpdate: _mouseMode ? (d) => _handleMousePanUpdate(d, padSize) : null,
                            child: Container(
                              width: double.infinity,
                              height: 96,
                              decoration: BoxDecoration(
                                color: const Color(0xFF050816),
                                borderRadius: BorderRadius.circular(12),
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
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (_mouseMode)
                            GlowBubbleButton(
                              onPressed: () => _sendCommand('action=mouse_click', 'Click'),
                              label: 'Click',
                              backgroundColor: const Color(0xFF0284C7),
                              compact: true,
                            ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=key&code=back', 'Back', silent: true),
                            label: 'Back',
                            backgroundColor: const Color(0xFF334155),
                            compact: true,
                          ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=key&code=home', 'Home', silent: true),
                            label: 'Home',
                            backgroundColor: const Color(0xFF334155),
                            compact: true,
                          ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=key&code=vol_down', 'Vol-', silent: true),
                            label: 'Vol-',
                            backgroundColor: const Color(0xFF334155),
                            compact: true,
                          ),
                          GlowBubbleButton(
                            onPressed: () => _sendCommand('action=key&code=vol_up', 'Vol+', silent: true),
                            label: 'Vol+',
                            backgroundColor: const Color(0xFF334155),
                            compact: true,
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
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GlowBubbleButton(
                      onPressed: () {
                        _sendMessageText(_messageController.text);
                        _messageController.clear();
                      },
                      icon: Icons.send_rounded,
                      label: 'Send',
                      backgroundColor: const Color(0xFF7C3AED),
                      glowColor: const Color(0xFFA78BFA),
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
                      GlowBubbleButton(
                        onPressed: () => _sendMessageText(preset),
                        backgroundColor: const Color(0xFF334155),
                        glowColor: const Color(0xFF38BDF8),
                        label: preset,
                        compact: true,
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                // Gemini 3.6 Android Agent
                _premiumCard(
                  borderColor: const Color(0xFF6366F1),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.auto_awesome, color: Color(0xFFA5B4FC), size: 20),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Gemini 3.6 Android Agent',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                            ),
                          ),
                          DropdownButton<String>(
                            value: _geminiModel,
                            underline: const SizedBox.shrink(),
                            items: const [
                              DropdownMenuItem(value: 'gemini-3.6-flash', child: Text('3.6-flash', style: TextStyle(fontSize: 12))),
                              DropdownMenuItem(value: 'gemini-3.6-pro', child: Text('3.6-pro', style: TextStyle(fontSize: 12))),
                              DropdownMenuItem(value: 'gemini-2.5-flash', child: Text('2.5-flash', style: TextStyle(fontSize: 12))),
                              DropdownMenuItem(value: 'gemini-2.5-pro', child: Text('2.5-pro', style: TextStyle(fontSize: 12))),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setState(() => _geminiModel = v);
                                if (_rememberGeminiKey) _savePref('gemini_model', v);
                              }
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
                                fillColor: const Color(0xFF050816),
                                hintText: 'Gemini API Key (AIza...)',
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GlowBubbleButton(
                            onPressed: () {
                              if (_rememberGeminiKey) {
                                _savePref('gemini_api_key', _geminiKeyController.text.trim());
                                _savePref('gemini_model', _geminiModel);
                                _showSnack('Gemini API key remembered');
                              } else {
                                _savePref('gemini_api_key', '');
                                _showSnack('Using key for this session only');
                              }
                            },
                            label: 'Save',
                            backgroundColor: const Color(0xFF4F46E5),
                            glowColor: const Color(0xFF818CF8),
                            compact: true,
                          ),
                        ],
                      ),
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text('Remember API key on this device', style: TextStyle(fontSize: 12)),
                        value: _rememberGeminiKey,
                        onChanged: (v) {
                          final val = v ?? true;
                          setState(() => _rememberGeminiKey = val);
                          _savePref('remember_gemini_key', val.toString());
                          if (val) {
                            _savePref('gemini_api_key', _geminiKeyController.text.trim());
                            _savePref('gemini_model', _geminiModel);
                          } else {
                            _savePref('gemini_api_key', '');
                          }
                        },
                      ),
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text(
                          'Agent Auto-Control (allow Lock / 15m Timer / Break Alert)',
                          style: TextStyle(fontSize: 12),
                        ),
                        value: _geminiAutoAction,
                        onChanged: (v) => setState(() => _geminiAutoAction = v ?? false),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _geminiPromptController,
                              decoration: InputDecoration(
                                filled: true,
                                fillColor: const Color(0xFF050816),
                                hintText: 'Ask Gemini 3.6 about TV...',
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            onPressed: _geminiBusy ? null : _voiceAskGemini,
                            icon: const Icon(Icons.mic, color: Color(0xFFA5B4FC)),
                            tooltip: 'Voice command',
                          ),
                          GlowBubbleButton(
                            onPressed: _geminiBusy
                                ? null
                                : () {
                                    final p = _geminiPromptController.text;
                                    _askGemini(customPrompt: p.isEmpty ? null : p);
                                  },
                            backgroundColor: const Color(0xFF6366F1),
                            glowColor: const Color(0xFFA5B4FC),
                            label: _geminiBusy ? '...' : 'Analyze',
                            compact: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final qp in const [
                            'Is this safe for kids?',
                            'Is this educational?',
                            'Should we take an eye break?',
                          ])
                            GlowBubbleButton(
                              onPressed: _geminiBusy ? null : () => _askGemini(customPrompt: qp),
                              backgroundColor: const Color(0xFF1E293B),
                              glowColor: const Color(0xFF818CF8),
                              label: qp,
                              compact: true,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
      ),
    );
  }
}
