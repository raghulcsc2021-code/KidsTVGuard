import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'mqtt_relay.dart';

void main() {
  runApp(const KidsTvGuardPhoneApp());
}

class KidsTvGuardPhoneApp extends StatefulWidget {
  const KidsTvGuardPhoneApp({super.key});

  @override
  State<KidsTvGuardPhoneApp> createState() => _KidsTvGuardPhoneAppState();
}

class _KidsTvGuardPhoneAppState extends State<KidsTvGuardPhoneApp> {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.kidstvguard.flutter.phone_viewer/native');
  bool _isDark = true;

  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    try {
      final saved = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'theme_mode'});
      if (mounted && saved == 'light') {
        setState(() => _isDark = false);
      }
    } catch (_) {}
  }

  Future<void> _toggleTheme() async {
    final next = !_isDark;
    setState(() => _isDark = next);
    try {
      await _nativeChannel.invokeMethod('savePref', {
        'key': 'theme_mode',
        'value': next ? 'dark' : 'light',
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KidsTVGuard Parent',
      debugShowCheckedModeBanner: false,
      themeMode: _isDark ? ThemeMode.dark : ThemeMode.light,
      theme: ThemeData.light().copyWith(
        scaffoldBackgroundColor: const Color(0xFFF1F5F9),
        colorScheme: const ColorScheme.light(
          primary: Color(0xFF0284C7),
          secondary: Color(0xFF16A34A),
          surface: Colors.white,
        ),
      ),
      darkTheme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF060B18),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF38BDF8),
          secondary: Color(0xFF22C55E),
          surface: Color(0xFF111A2E),
        ),
      ),
      home: PhoneViewerHomePage(isDark: _isDark, onToggleTheme: _toggleTheme),
    );
  }
}

class DiscoveredTv {
  DiscoveredTv({
    required this.ip,
    required this.port,
    required this.deviceName,
    required this.casting,
    required this.locked,
    this.roomCode = '',
    this.startedAtMs = 0,
  });

  final String ip;
  final int port;
  final String deviceName;
  final bool casting;
  final bool locked;
  final String roomCode;
  final int startedAtMs;

  String get url => 'http://$ip:$port';
}

class PhoneViewerHomePage extends StatefulWidget {
  const PhoneViewerHomePage({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
  });

  final bool isDark;
  final VoidCallback onToggleTheme;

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

  // Zero-delay control channel (UDP + persistent TCP on port 8081)
  RawDatagramSocket? _fastUdpSocket;
  Socket? _fastTcpSocket;
  String _fastControlHost = '';
  int _controlPort = 8081;
  int _audioSampleRate = 16000;

  bool _streamActive = false;
  bool _useRelayMode = false;
  bool _connected = false;
  bool _reachabilityOk = false;
  bool _lastNotifiedOnline = false;
  int _lastNotifiedStartedAtMs = 0;
  bool _scanning = false;
  bool _streamPaused = false;
  bool _audioEnabled = true;
  bool _tvAudioActive = false;
  bool _remoteControlReady = false;
  bool _castingOnTv = false;
  bool _locked = false;
  bool _bedtimeAlert = false;
  bool _nightFilter = false;
  bool _autoEyeCare = true;
  bool _speakMessage = true;
  bool _mouseMode = false;
  bool _directTouchOnVideo = true;
  bool _floatingWindow = false;
  bool _audioStarted = false;
  bool _rememberGeminiKey = true;
  bool _listeningVoice = false;
  Offset _pipOffset = const Offset(16, 80);

  int _safetyScore = 100;
  int _brightnessPct = 0;
  int _blueLightPct = 0;
  int _watchedSeconds = 0;
  int _rapidSceneChanges = 0;
  int _timerRemainingSec = 0;
  int _timerTotalSec = 0;
  int _fps = 0;
  int _framesInWindow = 0;

  int _bedtimeStartHour = 21;
  int _bedtimeEndHour = 6;
  int _dailyLimitMin = 120;

  String _deviceName = 'Android TV';
  String _remoteUrl = '';
  String _ipv6Url = '';
  bool _upnpMapped = false;
  String _portForwardStatus = '';
  String _eyeStrainRisk = 'LOW';
  String _quality = 'medium';
  String _aiSummary = 'Auto-scanning Wi-Fi for KidsTVGuard TV...';
  String _aiRiskForecast = 'Healthy viewing pace';
  String _aiRecommendation = 'Connect to TV for live AI insights';
  final List<String> _logs = <String>['Initializing KidsTVGuard Parent...'];
  final List<DiscoveredTv> _discoveredTvs = <DiscoveredTv>[];

  // Gemini Agent State
  String _geminiModel = 'gemini-3.6-flash';
  bool _geminiBusy = false;
  String _geminiReply = 'Save your Gemini 3.6 Flash API key, then tap Mic or Analyze.';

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
    _initStartup();
  }

  Future<void> _initStartup() async {
    try {
      await _nativeChannel.invokeMethod('requestPhonePermissions');
    } catch (_) {}
    await _loadSavedPrefs();
    // Auto-discover and connect directly on open
    await _scanWifiForTvs(autoConnect: true);
    if (!_connected && mounted && _urlController.text.trim().isNotEmpty) {
      _connect();
    }
  }

  Future<void> _loadSavedPrefs() async {
    try {
      final savedKey = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'gemini_api_key'});
      final savedModel = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'gemini_model'});
      final remember = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'remember_gemini_key'});
      final savedUrl = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_tv_url'});
      final savedRoom = await _nativeChannel.invokeMethod<String>('getPref', {'key': 'last_room_code'});
      if (!mounted) return;
      final shouldRemember = remember != '0';
      setState(() {
        _rememberGeminiKey = shouldRemember;
        if (savedModel != null && savedModel.isNotEmpty) {
          _geminiModel = savedModel;
        }
      });
      if (shouldRemember && savedKey != null && savedKey.isNotEmpty) {
        _geminiKeyController.text = savedKey;
      }
      if (savedUrl != null && savedUrl.isNotEmpty) {
        _urlController.text = savedUrl;
      }
      if (savedRoom != null && savedRoom.isNotEmpty) {
        _roomCodeController.text = savedRoom;
      }
    } catch (_) {}
  }

  Future<void> _savePref(String key, String value) async {
    try {
      await _nativeChannel.invokeMethod('savePref', {'key': key, 'value': value});
    } catch (_) {}
  }

  void _addLog(String entry) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '[$hh:$mm:$ss] $entry');
      if (_logs.length > 25) _logs.removeLast();
    });
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  Future<void> _initFastControlChannel(String baseUrl) async {
    _closeFastControlChannel();
    final uri = Uri.tryParse(baseUrl);
    final host = uri?.host ?? '';
    if (host.isEmpty) return;
    _fastControlHost = host;
    try {
      _fastUdpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    } catch (_) {}
    try {
      final sock = await Socket.connect(host, _controlPort, timeout: const Duration(seconds: 2));
      sock.setOption(SocketOption.tcpNoDelay, true);
      _fastTcpSocket = sock;
      sock.listen(
        (_) {},
        onError: (_) => _fastTcpSocket = null,
        onDone: () => _fastTcpSocket = null,
        cancelOnError: true,
      );
    } catch (_) {}
  }

  void _closeFastControlChannel() {
    try {
      _fastTcpSocket?.destroy();
    } catch (_) {}
    _fastTcpSocket = null;
    try {
      _fastUdpSocket?.close();
    } catch (_) {}
    _fastUdpSocket = null;
    _fastControlHost = '';
  }

  bool _sendFastChannelPacket(String query) {
    if (_useRelayMode || _fastControlHost.isEmpty) return false;
    var sent = false;
    try {
      if (_fastTcpSocket != null) {
        _fastTcpSocket!.write('$query\n');
        sent = true;
      }
    } catch (_) {
      _fastTcpSocket = null;
    }
    try {
      if (_fastUdpSocket != null) {
        final addr = InternetAddress.tryParse(_fastControlHost);
        if (addr != null) {
          _fastUdpSocket!.send(utf8.encode(query), addr, _controlPort);
          sent = true;
        }
      }
    } catch (_) {}
    return sent;
  }

  Future<void> _scanWifiForTvs({bool autoConnect = false}) async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _discoveredTvs.clear();
    });
    _addLog('Scanning Wi-Fi for KidsTVGuard TVs...');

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

      final seenIps = <String>{};
      final sub = socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg == null) return;
          try {
            final text = utf8.decode(dg.data);
            final json = jsonDecode(text) as Map<String, dynamic>;
            if (json['app'] == 'KidsTVGuard') {
              final ip = dg.address.address;
              final rc = (json['roomCode'] as String?) ?? '';
              final startedAt = (json['startedAtMs'] as num?)?.toInt() ?? 0;
              if (rc.isNotEmpty) {
                _roomCodeController.text = rc;
                _savePref('last_room_code', rc);
              }
              if (seenIps.add(ip) && mounted) {
                setState(() {
                  _discoveredTvs.add(
                    DiscoveredTv(
                      ip: ip,
                      port: (json['port'] as num?)?.toInt() ?? 8080,
                      deviceName: (json['deviceName'] as String?) ?? 'Android TV',
                      casting: (json['casting'] as bool?) ?? false,
                      locked: (json['locked'] as bool?) ?? false,
                      roomCode: rc,
                      startedAtMs: startedAt,
                    ),
                  );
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

      await Future<void>.delayed(const Duration(milliseconds: 1400));
      await sub.cancel();

      if (!mounted) return;
      if (_discoveredTvs.isNotEmpty) {
        final first = _discoveredTvs.first;
        _urlController.text = first.url;
        if (first.roomCode.isNotEmpty) {
          _roomCodeController.text = first.roomCode;
          _savePref('last_room_code', first.roomCode);
          _addLog('Auto-fetched Room Code: ${first.roomCode}');
        }
        _addLog('Found ${_discoveredTvs.length} TV(s): ${first.deviceName} (${first.url})');
        if (autoConnect) {
          _connect();
        }
      } else {
        _addLog('No TVs responded to auto-scan.');
      }
    } catch (e) {
      if (mounted) _addLog('Scan failed: $e');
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
        _showSnack('Enter the 6-digit Room Code shown on TV');
        return;
      }
      _savePref('last_room_code', code);
      setState(() {
        _connected = true;
        _streamPaused = false;
        _reachabilityOk = false;
      });
      _addLog('Connecting via Cloud Relay (Room: $code)...');

      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_connected) return;
        if (_timerRemainingSec > 0) {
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
          if (!_connected || _streamPaused) return;
          _lastFrameAt = DateTime.now();
          _framesInWindow++;
          _frameNotifier.value = jpeg;
        },
        onStatusJson: (jsonStr) {
          try {
            final data = jsonDecode(jsonStr) as Map<String, dynamic>;
            _applyStatusMap(data);
          } catch (_) {}
        },
        onStateChanged: (ok, status) {
          if (!mounted) return;
          setState(() => _reachabilityOk = ok);
          _addLog(status);
        },
      )..start();
      return;
    }

    final url = _baseUrl;
    if (url.isEmpty) return;

    _savePref('last_tv_url', url);
    setState(() {
      _connected = true;
      _streamPaused = false;
      _reachabilityOk = false;
    });
    _addLog('Connected directly to $url');

    _initFastControlChannel(url);
    _pollStatus();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _pollStatus());
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_connected) return;
      if (_timerRemainingSec > 0) {
        setState(() => _timerRemainingSec--);
      }
    });
    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _fps = _framesInWindow;
        _framesInWindow = 0;
      });
      if (_connected && !_streamPaused) {
        final stale = _lastFrameAt == null ||
            DateTime.now().difference(_lastFrameAt!).inSeconds >= 3;
        if (stale && !_streamActive) {
          _startMjpegStream();
        } else if (stale) {
          _fetchSingleFrame();
        }
      }
    });

    _startMjpegStream();
    if (_audioEnabled) {
      _startAudio();
    }
  }

  void _disconnect({bool silent = false, bool updateUi = true}) {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    _fpsTimer?.cancel();
    _mqttRelay?.stop();
    _mqttRelay = null;
    _closeFastControlChannel();
    _stopMjpegStream();
    _stopAudio();
    _frameNotifier.value = null;
    if (!updateUi || !mounted) return;
    setState(() {
      _connected = false;
      _reachabilityOk = false;
      _fps = 0;
    });
    if (!silent) _addLog('Disconnected.');
  }

  Future<void> _syncScreenCast() async {
    if (!_connected) {
      _connect();
      return;
    }
    _showSnack('Requesting TV screen & audio cast...');
    final action = _castingOnTv ? 'sync_cast' : 'request_cast';
    await _sendCommand('action=$action', 'Cast request sent to TV', silent: true);
    _stopMjpegStream();
    _startMjpegStream();
    if (_audioEnabled) {
      await _startAudio();
    }
    await Future<void>.delayed(const Duration(milliseconds: 350));
    _pollStatus();
  }

  Future<void> _startAudio() async {
    if (!_connected || !_audioEnabled || _useRelayMode) return;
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
      _showSnack('TV Audio ON');
    } else {
      _stopAudio();
      _showSnack('TV Audio Muted');
    }
  }

  void _stopMjpegStream() {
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

  Future<void> _startMjpegStream() async {
    if (!_connected || _streamPaused || _streamActive) return;
    _streamActive = true;

    // 1. Primary: Zero-delay WebSocket binary frame stream (/ws_video)
    try {
      final baseUri = Uri.parse(_baseUrl);
      final wsScheme = baseUri.scheme == 'https' ? 'wss' : 'ws';
      final wsUri = baseUri.replace(scheme: wsScheme, path: '/ws_video');
      final ws = await WebSocket.connect(wsUri.toString())
          .timeout(const Duration(seconds: 5));
      if (!_connected || _streamPaused) {
        await ws.close();
        _streamActive = false;
        return;
      }
      _videoWs = ws;
      _videoWsSub = ws.listen(
        (dynamic data) {
          if (!_connected || _streamPaused) return;
          if (data is List<int> && data.isNotEmpty) {
            final bytes = data is Uint8List ? data : Uint8List.fromList(data);
            _lastFrameAt = DateTime.now();
            _framesInWindow++;
            _frameNotifier.value = bytes;
          }
        },
        onError: (_) => _stopMjpegStream(),
        onDone: () => _stopMjpegStream(),
        cancelOnError: true,
      );
      return;
    } catch (_) {
      // Fall back to HTTP MJPEG /stream
      _videoWs = null;
    }

    // 2. Fallback: HTTP MJPEG (/stream)
    final url = '$_baseUrl/stream';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false;
    _streamClient = client;

    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) {
        _stopMjpegStream();
        return;
      }

      final buffer = <int>[];
      int? soiIndex;

      _streamSub = res.listen(
        (chunk) {
          if (!_connected || _streamPaused) return;
          buffer.addAll(chunk);

          if (buffer.length > 2 * 1024 * 1024) {
            buffer.clear();
            soiIndex = null;
            return;
          }

          Uint8List? latestDecoded;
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
                if (buffer.length > 2) {
                  buffer.removeRange(0, buffer.length - 1);
                }
                break;
              }
              if (found > 0) {
                buffer.removeRange(0, found);
              }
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

            latestDecoded = Uint8List.fromList(buffer.sublist(0, eoiIndex));
            buffer.removeRange(0, eoiIndex);
            soiIndex = null;
            _framesInWindow++;
          }

          if (latestDecoded != null) {
            _lastFrameAt = DateTime.now();
            _frameNotifier.value = latestDecoded;
          }
        },
        onError: (_) => _stopMjpegStream(),
        onDone: () => _stopMjpegStream(),
        cancelOnError: true,
      );
    } catch (_) {
      _stopMjpegStream();
    }
  }

  Future<void> _fetchSingleFrame() async {
    if (!_connected || _streamPaused) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/frame'));
      final res = await req.close();
      if (res.statusCode == 200) {
        final bytes = await res.fold<BytesBuilder>(
          BytesBuilder(),
          (b, d) => b..add(d),
        );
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
    final sampleRate = (data['audioSampleRate'] as num?)?.toInt() ?? 24000;
    final ctrlPort = (data['controlPort'] as num?)?.toInt() ?? 8081;
    final room = (data['roomCode'] as String?) ?? '';
    final startedAtMs = (data['startedAtMs'] as num?)?.toInt() ?? 0;
    final devName = (data['deviceName'] as String?) ?? _deviceName;
    if (room.isNotEmpty) {
      if (_roomCodeController.text.trim() != room) {
        _roomCodeController.text = room;
      }
      _savePref('last_room_code', room);
    }

    final shouldNotifyOnline = !_lastNotifiedOnline ||
        (startedAtMs > 0 && startedAtMs != _lastNotifiedStartedAtMs);
    if (shouldNotifyOnline) {
      _lastNotifiedOnline = true;
      _lastNotifiedStartedAtMs = startedAtMs;
      final now = DateTime.now();
      final ts = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
      _addLog('TV ONLINE: $devName at $ts');
      _nativeChannel.invokeMethod('notifyTvOnline', {
        'title': '$devName is ON & Running',
        'body': 'Detected active at $ts • Tap to monitor live.',
      }).catchError((_) {});
    }

    setState(() {
      _reachabilityOk = true;
      _controlPort = ctrlPort;
      _audioSampleRate = sampleRate;
      _castingOnTv = (data['casting'] as bool?) ?? false;
      _tvAudioActive = audioNow;
      _remoteControlReady = (data['remoteControlReady'] as bool?) ?? false;
      _nightFilter = (data['nightFilter'] as bool?) ?? false;
      _autoEyeCare = (data['autoEyeCare'] as bool?) ?? _autoEyeCare;
      _locked = (data['locked'] as bool?) ?? false;
      _bedtimeAlert = (data['bedtimeAlert'] as bool?) ?? false;
      _safetyScore = (data['safetyScore'] as num?)?.toInt() ?? 100;
      _brightnessPct = (data['brightnessPct'] as num?)?.toInt() ?? 0;
      _blueLightPct = (data['blueLightPct'] as num?)?.toInt() ?? 0;
      _watchedSeconds = (data['watchedSeconds'] as num?)?.toInt() ?? 0;
      _rapidSceneChanges = (data['rapidSceneChanges'] as num?)?.toInt() ?? 0;
      _timerRemainingSec = (data['timerRemainingSec'] as num?)?.toInt() ?? 0;
      _timerTotalSec = (data['timerTotalSec'] as num?)?.toInt() ?? 0;
      _eyeStrainRisk = (data['eyeStrainRisk'] as String?) ?? 'LOW';
      _quality = (data['quality'] as String?) ?? _quality;
      _deviceName = devName;
      _bedtimeStartHour = (data['bedtimeStartHour'] as num?)?.toInt() ?? _bedtimeStartHour;
      _bedtimeEndHour = (data['bedtimeEndHour'] as num?)?.toInt() ?? _bedtimeEndHour;
      _dailyLimitMin = (data['dailyLimitMin'] as num?)?.toInt() ?? _dailyLimitMin;
      _aiSummary = (data['summary'] as String?) ?? _aiSummary;
      _aiRiskForecast = (data['aiRiskForecast'] as String?) ?? _aiRiskForecast;
      _aiRecommendation = (data['aiRecommendation'] as String?) ?? _aiRecommendation;
      final pubIp = (data['publicIp'] as String?) ?? '';
      if (pubIp.isNotEmpty) {
        _remoteUrl = 'http://$pubIp:8080';
      }
      final ipv6 = (data['ipv6Address'] as String?) ?? '';
      if (ipv6.isNotEmpty) {
        _ipv6Url = 'http://[$ipv6]:8080';
      }
      _upnpMapped = (data['upnpMapped'] as bool?) ?? _upnpMapped;
      _portForwardStatus = (data['portForwardStatus'] as String?) ?? _portForwardStatus;
    });
    if (!_useRelayMode && _audioEnabled && audioNow && !_audioStarted) {
      _startAudio();
    }
  }

  Future<void> _pollStatus() async {
    if (!_connected || _useRelayMode) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/status'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final data = jsonDecode(body) as Map<String, dynamic>;
      _applyStatusMap(data);
    } catch (_) {
      if (mounted && _reachabilityOk) {
        _lastNotifiedOnline = false;
        setState(() => _reachabilityOk = false);
      }
    } finally {
      client.close();
    }
  }

  void _sendZeroDelay(String query, {String? logLabel}) {
    if (_useRelayMode) {
      _mqttRelay?.sendCommand(query);
      if (logLabel != null) _addLog(logLabel);
      return;
    }
    if (_sendFastChannelPacket(query)) {
      if (logLabel != null) _addLog(logLabel);
      return;
    }
    _sendCommand(query, logLabel ?? query, silent: logLabel == null);
  }

  Future<bool> _sendCommand(String query, String label, {bool silent = false}) async {
    if (_useRelayMode) {
      if (_mqttRelay == null || !_mqttRelay!.isConnected) {
        if (!silent) _showSnack('Cloud Relay not connected yet');
        return false;
      }
      _mqttRelay!.sendCommand(query);
      if (!silent) {
        _addLog(label);
        _showSnack(label);
      }
      return true;
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/command?$query'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      if (!mounted) return false;
      if (res.statusCode < 300) {
        bool ok = true;
        try {
          final parsed = jsonDecode(body);
          if (parsed is Map && parsed['ok'] == false) ok = false;
        } catch (_) {}
        if (!silent) {
          _addLog(ok ? label : '$label (enable Touch/Mouse on TV)');
          _showSnack(ok ? label : 'Enable Touch/Mouse on TV Accessibility');
        }
        if (!silent) _pollStatus();
        return ok;
      } else {
        if (!silent) {
          _addLog('Failed (HTTP ${res.statusCode})');
          _showSnack('Command failed (HTTP ${res.statusCode})');
        }
        return false;
      }
    } catch (e) {
      if (mounted && !silent) {
        _addLog('Command error: $e');
        _showSnack('Not connected to TV');
      }
      return false;
    } finally {
      client.close();
    }
  }

  void _sendMessageText(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final encoded = Uri.encodeComponent(clean);
    final speakFlag = _speakMessage ? '1' : '0';
    _sendCommand('action=message&text=$encoded&speak=$speakFlag', 'Message sent: "$clean"');
  }

  void _sendTapOnVideo(TapDownDetails details, BoxConstraints constraints) {
    if (!_connected || !_directTouchOnVideo) return;
    final nx = (details.localPosition.dx / constraints.maxWidth).clamp(0.01, 0.99);
    final ny = (details.localPosition.dy / constraints.maxHeight).clamp(0.01, 0.99);
    if (_mouseMode) {
      _sendZeroDelay('action=mouse_set&x=${nx.toStringAsFixed(3)}&y=${ny.toStringAsFixed(3)}');
      _sendZeroDelay('action=mouse_click');
    } else {
      _sendZeroDelay('action=touch&x=${nx.toStringAsFixed(3)}&y=${ny.toStringAsFixed(3)}');
    }
  }

  void _handleMousePanUpdate(DragUpdateDetails details, Size padSize) {
    if (!_connected) return;
    _pendingMouseDx += details.delta.dx / padSize.width;
    _pendingMouseDy += details.delta.dy / padSize.height;

    final now = DateTime.now();
    if (now.difference(_lastMouseSend).inMilliseconds >= 16) {
      final dx = (_pendingMouseDx * 1.45).toStringAsFixed(4);
      final dy = (_pendingMouseDy * 1.45).toStringAsFixed(4);
      _pendingMouseDx = 0;
      _pendingMouseDy = 0;
      _lastMouseSend = now;
      _sendZeroDelay('action=mouse_move&dx=$dx&dy=$dy');
    }
  }

  Future<void> _confirmPowerOffTv() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF111A2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0xFFEF4444), width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(Icons.power_settings_new, color: Color(0xFFEF4444)),
            SizedBox(width: 10),
            Text('Power Off Android TV Box?'),
          ],
        ),
        content: const Text(
          'This will turn off or sleep the Android TV Box immediately.',
          style: TextStyle(color: Color(0xFFCBD5E1)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx, true);
              _sendCommand('action=sleep', 'Sleep Screen sent to Android TV Box');
            },
            icon: const Icon(Icons.bedtime),
            label: const Text('Sleep Screen'),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx, true);
              _sendCommand('action=power_off', 'Power Off sent to Android TV Box');
            },
            icon: const Icon(Icons.power_settings_new),
            label: const Text('Power Off'),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      _addLog('Power action triggered by parent.');
    }
  }

  Future<void> _startVoiceAiCommand() async {
    if (_listeningVoice) return;
    setState(() => _listeningVoice = true);
    try {
      final spoken = await _nativeChannel.invokeMethod<String>('startVoiceCommand') ?? '';
      if (!mounted) return;
      final clean = spoken.trim();
      if (clean.isEmpty) {
        _showSnack('No voice command detected');
        return;
      }
      _geminiPromptController.text = clean;
      final lower = clean.toLowerCase();
      _addLog('Voice AI: "$clean"');

      // Instant local command execution for zero-delay response
      if (lower.contains('power off') || lower.contains('turn off tv') || lower.contains('shut down')) {
        await _sendCommand('action=power_off', 'Voice: Power Off TV Box');
      } else if (lower.contains('sleep')) {
        await _sendCommand('action=sleep', 'Voice: Sleep Screen');
      } else if (lower.contains('lock') || lower.contains('stop tv')) {
        await _sendCommand('action=stop', 'Voice: TV Locked');
      } else if (lower.contains('unlock') || lower.contains('resume tv') || lower.contains('start tv')) {
        await _sendCommand('action=start', 'Voice: TV Unlocked');
      } else if (lower.contains('sync') || lower.contains('cast screen')) {
        await _syncScreenCast();
      } else if (lower.contains('mute')) {
        _sendZeroDelay('action=key&code=mute', logLabel: 'Voice: Mute');
      } else if (lower.contains('volume up') || lower.contains('louder')) {
        _sendZeroDelay('action=key&code=vol_up', logLabel: 'Voice: Volume Up');
      } else if (lower.contains('volume down') || lower.contains('quieter')) {
        _sendZeroDelay('action=key&code=vol_down', logLabel: 'Voice: Volume Down');
      } else if (lower.contains('pause') || lower.contains('play')) {
        _sendZeroDelay('action=key&code=play_pause', logLabel: 'Voice: Play/Pause');
      } else if (lower.contains('home')) {
        _sendZeroDelay('action=key&code=home', logLabel: 'Voice: Home');
      } else if (lower.contains('back')) {
        _sendZeroDelay('action=key&code=back', logLabel: 'Voice: Back');
      } else if (lower.contains('night filter') || lower.contains('eye care')) {
        final on = !lower.contains('off');
        setState(() => _nightFilter = on);
        await _sendCommand('action=night_filter&enabled=${on ? 1 : 0}', 'Voice: Night Filter ${on ? 'ON' : 'OFF'}');
      } else if (lower.contains('clear timer') || lower.contains('cancel timer')) {
        await _sendCommand('action=cancel_timer', 'Voice: Timer Cleared');
      } else if (lower.contains('timer')) {
        final match = RegExp(r'(\d+)').firstMatch(lower);
        final mins = int.tryParse(match?.group(1) ?? '') ?? 15;
        await _sendCommand('action=timer&minutes=$mins', 'Voice: ${mins}m Timer Set');
      } else if (lower.startsWith('say ') || lower.startsWith('send message ') || lower.startsWith('tell kids ')) {
        final msg = clean
            .replaceFirst(RegExp(r'^(say|send message|tell kids)\s+', caseSensitive: false), '')
            .trim();
        if (msg.isNotEmpty) {
          _sendMessageText(msg);
        }
      } else {
        // Ask Gemini AI Agent directly for open-ended questions or screen analysis
        await _askGemini(customPrompt: clean);
      }
      _showSnack('Executed: "$clean"');
    } catch (e) {
      if (mounted) _showSnack('Voice error: $e');
    } finally {
      if (mounted) setState(() => _listeningVoice = false);
    }
  }

  Future<void> _saveSnapshot() async {
    final bytes = _frameNotifier.value;
    if (bytes == null) {
      _addLog('No frame available to save yet.');
      return;
    }
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File('${Directory.systemTemp.path}/kidstvguard_snap_$ts.jpg');
      await file.writeAsBytes(bytes);
      _addLog('Snapshot saved: ${file.path}');
      _showSnack('Snapshot saved (${bytes.length ~/ 1024} KB)');
    } catch (e) {
      _addLog('Snapshot save failed: $e');
    }
  }

  Future<void> _askGemini({String? customPrompt}) async {
    final apiKey = _geminiKeyController.text.trim();
    if (apiKey.isEmpty) {
      _showSnack('Please enter your Gemini API key first');
      return;
    }
    if (_rememberGeminiKey) {
      await _savePref('gemini_api_key', apiKey);
    } else {
      await _savePref('gemini_api_key', '');
    }
    await _savePref('gemini_model', _geminiModel);

    setState(() {
      _geminiBusy = true;
      _geminiReply = 'Analyzing with $_geminiModel...';
    });

    final frame = _frameNotifier.value;
    final promptText = (customPrompt != null && customPrompt.trim().isNotEmpty)
        ? customPrompt.trim()
        : 'You are KidsTVGuard AI, a helpful parental-control assistant. '
            'Analyze what is currently on the TV screen (if an image is attached) along with these viewing stats: '
            'Safety Score: $_safetyScore/100, Eye-Strain Risk: $_eyeStrainRisk, '
            'Brightness: $_brightnessPct%, Blue Light: $_blueLightPct%, '
            'Watched: ${_watchedSeconds ~/ 60} min, Bedtime Alert: $_bedtimeAlert. '
            'Give a concise 2-3 sentence summary for the parent and recommend whether to continue, take a break, or lock the TV.';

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
        final text = resParts?.map((p) => p['text'] ?? '').join('\n').trim() ?? 'No response text.';
        setState(() => _geminiReply = text);
        _addLog('Gemini AI analysis updated');
      } else {
        final errMsg = (json['error']?['message'] as String?) ?? 'HTTP ${res.statusCode}';
        setState(() => _geminiReply = 'Gemini error: $errMsg');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _geminiReply = 'Gemini request failed: $e');
      }
    } finally {
      client.close();
      if (mounted) setState(() => _geminiBusy = false);
    }
  }

  Future<void> _showCustomTimerDialog() async {
    int minutes = 20;
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF111A2E),
          title: const Text('Set Custom TV Timer'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$minutes minutes',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFFBBF24),
                ),
              ),
              Slider(
                value: minutes.toDouble(),
                min: 1,
                max: 180,
                divisions: 179,
                onChanged: (v) => setDialogState(() => minutes = v.round()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, minutes),
              child: const Text('Start Timer'),
            ),
          ],
        ),
      ),
    );
    if (selected != null) {
      await _sendCommand('action=timer&minutes=$selected', 'Custom ${selected}m timer sent');
    }
  }

  Future<void> _showSettingsDialog() async {
    int bStart = _bedtimeStartHour;
    int bEnd = _bedtimeEndHour;
    int dLimit = _dailyLimitMin;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF111A2E),
          title: const Text('Bedtime & Daily Limit'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Bedtime Start'),
                  DropdownButton<int>(
                    value: bStart,
                    items: List.generate(
                      24,
                      (h) => DropdownMenuItem(value: h, child: Text('$h:00')),
                    ),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => bStart = v);
                    },
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Bedtime End'),
                  DropdownButton<int>(
                    value: bEnd,
                    items: List.generate(
                      24,
                      (h) => DropdownMenuItem(value: h, child: Text('$h:00')),
                    ),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => bEnd = v);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('Daily Watch Limit: $dLimit min'),
              Slider(
                value: dLimit.toDouble(),
                min: 30,
                max: 300,
                divisions: 18,
                onChanged: (v) => setDialogState(() => dLimit = v.round()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      await _sendCommand(
        'action=settings&bedtimeStart=$bStart&bedtimeEnd=$bEnd&dailyLimit=$dLimit',
        'Updated bedtime ($bStart:00-$bEnd:00) & daily limit (${dLimit}m)',
      );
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
    Timer? hideControlsTimer;

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setFsState) {
            void revealControls() {
              hideControlsTimer?.cancel();
              setFsState(() => showControls = true);
              hideControlsTimer = Timer(const Duration(seconds: 5), () {
                if (ctx.mounted) {
                  setFsState(() => showControls = false);
                }
              });
            }

            return Scaffold(
              backgroundColor: Colors.black,
              body: GestureDetector(
                onVerticalDragEnd: (details) {
                  final v = details.primaryVelocity ?? 0;
                  if (v < -150) {
                    revealControls();
                  } else if (v > 150) {
                    hideControlsTimer?.cancel();
                    setFsState(() => showControls = false);
                  }
                },
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: LayoutBuilder(
                        builder: (context, constraints) => GestureDetector(
                          onTapDown: (d) => _sendTapOnVideo(d, constraints),
                          onPanUpdate: _mouseMode
                              ? (d) => _handleMousePanUpdate(
                                    d,
                                    Size(constraints.maxWidth, constraints.maxHeight),
                                  )
                              : null,
                          child: ValueListenableBuilder<Uint8List?>(
                            valueListenable: _frameNotifier,
                            builder: (_, bytes, _) {
                              if (bytes == null) {
                                return const Center(
                                  child: Text(
                                    'Waiting for live TV frames...',
                                    style: TextStyle(color: Color(0xFF94A3B8)),
                                  ),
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
                        onVerticalDragEnd: (details) {
                          if ((details.primaryVelocity ?? 0) < -80) {
                            revealControls();
                          }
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
                            color: const Color(0xDD0B1120),
                            borderRadius: BorderRadius.circular(28),
                            border: Border.all(color: const Color(0xFF38BDF8)),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF38BDF8).withValues(alpha: 0.3),
                                blurRadius: 18,
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '$_deviceName • ${_mouseMode ? 'Mouse' : 'Touch'}',
                                  style: const TextStyle(fontSize: 12, color: Colors.white),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                onPressed: () {
                                  setState(() => _mouseMode = !_mouseMode);
                                  setFsState(() {});
                                  revealControls();
                                },
                                icon: Icon(
                                  _mouseMode ? Icons.mouse : Icons.touch_app,
                                  color: _mouseMode ? const Color(0xFF38BDF8) : Colors.white,
                                ),
                              ),
                              IconButton(
                                onPressed: () {
                                  _syncScreenCast();
                                  revealControls();
                                },
                                icon: const Icon(Icons.sync, color: Color(0xFF22C55E)),
                              ),
                              IconButton(
                                onPressed: () {
                                  _toggleAudio();
                                  revealControls();
                                },
                                icon: Icon(_audioEnabled ? Icons.volume_up : Icons.volume_off),
                              ),
                              IconButton(
                                onPressed: () {
                                  _sendZeroDelay('action=key&code=back');
                                  revealControls();
                                },
                                icon: const Icon(Icons.arrow_back),
                              ),
                              IconButton(
                                onPressed: () {
                                  _sendZeroDelay('action=key&code=home');
                                  revealControls();
                                },
                                icon: const Icon(Icons.home),
                              ),
                              IconButton(
                                onPressed: () {
                                  hideControlsTimer?.cancel();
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
    hideControlsTimer?.cancel();

    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  }

  String _formatDuration(int totalSeconds) {
    final hrs = totalSeconds ~/ 3600;
    final mins = (totalSeconds % 3600) ~/ 60;
    final secs = totalSeconds % 60;
    if (hrs > 0) {
      return '${hrs}h ${mins.toString().padLeft(2, '0')}m ${secs.toString().padLeft(2, '0')}s';
    }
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
        ? '${_formatDuration(_timerRemainingSec)} remaining'
        : (_locked ? 'LOCKED' : 'No limit active');
    final progress = (_timerTotalSec > 0 && _timerRemainingSec > 0)
        ? (_timerRemainingSec / _timerTotalSec).clamp(0.0, 1.0)
        : 0.0;

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: widget.isDark
                ? const [Color(0xFF060B18), Color(0xFF0D1528), Color(0xFF091224)]
                : const [Color(0xFFF8FAFC), Color(0xFFE0F2FE), Color(0xFFF1F5F9)],
          ),
        ),
        child: SafeArea(
          child: Stack(
            children: [
              SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Top Header
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0EA5E9).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFF38BDF8), width: 1.5),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
                                blurRadius: 14,
                              ),
                            ],
                          ),
                          child: const Icon(Icons.shield_moon_outlined, color: Color(0xFF38BDF8), size: 22),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      'KidsTVGuard',
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        color: widget.isDark ? Colors.white : const Color(0xFF0F172A),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _PhoneOnlineLed(online: _reachabilityOk),
                                ],
                              ),
                              Text(
                                _reachabilityOk ? 'ONLINE • Live Sync & AI Voice' : 'OFFLINE • Waiting for TV',
                                style: TextStyle(
                                  color: _reachabilityOk
                                      ? const Color(0xFF22C55E)
                                      : const Color(0xFFEF4444),
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: _startVoiceAiCommand,
                          icon: Icon(
                            _listeningVoice ? Icons.mic : Icons.mic_none,
                            color: _listeningVoice ? const Color(0xFF22C55E) : const Color(0xFF818CF8),
                          ),
                          tooltip: 'Voice AI Command',
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: widget.onToggleTheme,
                          icon: Icon(
                            widget.isDark ? Icons.light_mode : Icons.dark_mode,
                            color: widget.isDark ? const Color(0xFFFBBF24) : const Color(0xFF6366F1),
                          ),
                          tooltip: 'Switch Theme',
                        ),
                        _PhoneGlowButton(
                          icon: Icons.power_settings_new,
                          label: 'Off',
                          glowColor: const Color(0xFFEF4444),
                          compact: true,
                          isActive: _connected,
                          onPressed: _connected ? _confirmPowerOffTv : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Network Mode Switch
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: false,
                            icon: Icon(Icons.wifi, size: 16),
                            label: Text('Home Wi-Fi (Direct)', style: TextStyle(fontSize: 12)),
                          ),
                          ButtonSegment(
                            value: true,
                            icon: Icon(Icons.cloud_done, size: 16),
                            label: Text('Any Network (Room Code)', style: TextStyle(fontSize: 12)),
                          ),
                        ],
                        selected: {_useRelayMode},
                        onSelectionChanged: (s) {
                          setState(() => _useRelayMode = s.first);
                        },
                      ),
                    ),
                    const SizedBox(height: 10),

                    if (_useRelayMode)
                      TextField(
                        controller: _roomCodeController,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: const Color(0xFF111A2E),
                          hintText: 'Enter 6-digit Room Code shown on TV',
                          prefixIcon: const Icon(Icons.key, size: 18),
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(color: Color(0xFF1E293B)),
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
                                fillColor: const Color(0xFF111A2E),
                                hintText: 'http://<TV-IP>:8080',
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(color: Color(0xFF1E293B)),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _PhoneGlowButton(
                            icon: _scanning ? Icons.hourglass_top : Icons.wifi_find,
                            label: _scanning ? 'Scanning' : 'Scan',
                            glowColor: const Color(0xFF38BDF8),
                            isActive: _scanning,
                            onPressed: _scanning ? null : () => _scanWifiForTvs(),
                          ),
                        ],
                      ),

                    if (_discoveredTvs.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: _discoveredTvs
                            .map(
                              (tv) => ActionChip(
                                avatar: Icon(
                                  tv.casting ? Icons.cast_connected : Icons.tv,
                                  size: 16,
                                  color: const Color(0xFF38BDF8),
                                ),
                                label: Text('${tv.deviceName} (${tv.ip})'),
                                onPressed: () {
                                  _urlController.text = tv.url;
                                  _connect();
                                },
                              ),
                            )
                            .toList(),
                      ),
                    ],
                    if (_remoteUrl.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          ActionChip(
                            avatar: Icon(
                              Icons.public,
                              size: 16,
                              color: _upnpMapped ? const Color(0xFF4ADE80) : const Color(0xFFFBBF24),
                            ),
                            label: Text('Remote: $_remoteUrl', style: const TextStyle(fontSize: 12)),
                            onPressed: () {
                              _urlController.text = _remoteUrl;
                              _connect();
                            },
                          ),
                          if (_ipv6Url.isNotEmpty)
                            ActionChip(
                              avatar: const Icon(Icons.lan, size: 16, color: Color(0xFF7DD3FC)),
                              label: const Text('Use IPv6', style: TextStyle(fontSize: 12)),
                              onPressed: () {
                                _urlController.text = _ipv6Url;
                                _connect();
                              },
                            ),
                        ],
                      ),
                    ],
                    if (_portForwardStatus.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        _portForwardStatus,
                        style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                      ),
                    ],
                    const SizedBox(height: 10),

                    // Primary Connect / Sync / Disconnect Row with Glowing Outlines
                    Row(
                      children: [
                        Expanded(
                          child: _PhoneGlowButton(
                            icon: _connected ? Icons.refresh : Icons.play_arrow,
                            label: _connected ? 'Reconnect' : 'Connect Live',
                            glowColor: const Color(0xFF38BDF8),
                            isActive: !_connected,
                            onPressed: _connect,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PhoneGlowButton(
                            icon: Icons.sync,
                            label: 'Sync Screen',
                            glowColor: const Color(0xFF22C55E),
                            isActive: _connected && !_castingOnTv,
                            onPressed: _syncScreenCast,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _PhoneGlowButton(
                          icon: Icons.link_off,
                          label: 'Off',
                          glowColor: const Color(0xFF94A3B8),
                          compact: true,
                          onPressed: _connected ? () => _disconnect() : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Live TV Screen + Audio Cast Preview
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _locked
                              ? const Color(0xFFEF4444)
                              : (_reachabilityOk ? const Color(0xFF38BDF8) : const Color(0xFF1E293B)),
                          width: 1.5,
                        ),
                        boxShadow: [
                          if (_reachabilityOk)
                            BoxShadow(
                              color: (_locked ? const Color(0xFFEF4444) : const Color(0xFF38BDF8))
                                  .withValues(alpha: 0.22),
                              blurRadius: 20,
                            ),
                        ],
                      ),
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            child: Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _reachabilityOk
                                        ? (_castingOnTv ? const Color(0xFF22C55E) : const Color(0xFFF59E0B))
                                        : const Color(0xFF64748B),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    !_connected
                                        ? 'TV Screen Preview (Disconnected)'
                                        : (_reachabilityOk
                                            ? '$_deviceName • $_fps FPS • ${_tvAudioActive && _audioEnabled ? 'Audio LIVE' : 'Audio OFF'}'
                                            : 'Connecting to TV...'),
                                    style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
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
                                  tooltip: _audioEnabled ? 'Mute TV Audio' : 'Unmute TV Audio',
                                ),
                                if (_connected) ...[
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _syncScreenCast,
                                    icon: const Icon(Icons.sync, size: 20, color: Color(0xFF22C55E)),
                                    tooltip: 'Sync Screen & Audio',
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () {
                                      setState(() => _streamPaused = !_streamPaused);
                                      if (_streamPaused) {
                                        _stopMjpegStream();
                                      } else {
                                        _startMjpegStream();
                                      }
                                    },
                                    icon: Icon(
                                      _streamPaused ? Icons.play_circle : Icons.pause_circle,
                                      size: 20,
                                    ),
                                    tooltip: _streamPaused ? 'Resume Stream' : 'Pause Stream',
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _saveSnapshot,
                                    icon: const Icon(Icons.camera_alt_outlined, size: 19),
                                    tooltip: 'Save Snapshot',
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => setState(() => _floatingWindow = !_floatingWindow),
                                    icon: Icon(
                                      Icons.picture_in_picture_alt,
                                      size: 20,
                                      color: _floatingWindow
                                          ? const Color(0xFF38BDF8)
                                          : const Color(0xFFCBD5E1),
                                    ),
                                    tooltip: 'Floating TV Window',
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _openFullscreenStream,
                                    icon: const Icon(Icons.fullscreen, size: 22),
                                    tooltip: 'Fullscreen',
                                  ),
                                ],
                              ],
                            ),
                          ),
                          AspectRatio(
                            aspectRatio: 16 / 9,
                            child: ClipRRect(
                              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(14)),
                              child: LayoutBuilder(
                                builder: (context, constraints) => GestureDetector(
                                  onTapDown: (d) => _sendTapOnVideo(d, constraints),
                                  onPanUpdate: _mouseMode
                                      ? (d) => _handleMousePanUpdate(
                                            d,
                                            Size(constraints.maxWidth, constraints.maxHeight),
                                          )
                                      : null,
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
                                                  ? 'Syncing TV screen & audio...'
                                                  : 'Tap "Connect Live" or "Sync Screen" to mirror TV',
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
                                            child: _PhoneGlowButton(
                                              icon: Icons.cast_connected,
                                              label: 'Tap to Request TV Cast',
                                              glowColor: const Color(0xFF0284C7),
                                              isActive: true,
                                              onPressed: _syncScreenCast,
                                            ),
                                          ),
                                        ),
                                      if (_locked)
                                        Positioned(
                                          top: 8,
                                          right: 8,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: const Color(0xCCDC2626),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: const Text(
                                              'TV LOCKED',
                                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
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
                    const SizedBox(height: 10),

                    // Quality & Direct Touch & Night Filter Bar
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text('Quality:', style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
                        for (final lvl in ['low', 'medium', 'high'])
                          ChoiceChip(
                            label: Text(lvl.toUpperCase(), style: const TextStyle(fontSize: 11)),
                            selected: _quality == lvl,
                            selectedColor: const Color(0xFF0284C7),
                            onSelected: (_) {
                              setState(() => _quality = lvl);
                              _sendCommand('action=quality&level=$lvl', 'Quality: $lvl');
                            },
                          ),
                        FilterChip(
                          label: const Text('Tap Video', style: TextStyle(fontSize: 11)),
                          selected: _directTouchOnVideo,
                          selectedColor: const Color(0xFF0284C7),
                          onSelected: (v) => setState(() => _directTouchOnVideo = v),
                        ),
                        FilterChip(
                          avatar: const Icon(Icons.nightlight_round, size: 14),
                          label: const Text('Eye Care Filter', style: TextStyle(fontSize: 11)),
                          selected: _nightFilter,
                          selectedColor: const Color(0xFFD97706),
                          onSelected: (v) {
                            setState(() => _nightFilter = v);
                            _sendCommand(
                              'action=night_filter&enabled=${v ? 1 : 0}',
                              v ? 'Eye-Care Night Filter ON' : 'Eye-Care Night Filter OFF',
                            );
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Zero-Delay TV Remote: Mouse Pointer + Touchpad + D-Pad + Media
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF111A2E),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFF1E293B)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  'Zero-Delay Remote (${_mouseMode ? 'Mouse Pointer' : 'Touch / Swipe'})',
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                                ),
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
                              'Enable "KidsTVGuard" in TV Accessibility Settings for mouse, touch & auto-cast.',
                              style: TextStyle(fontSize: 11, color: Color(0xFFFBBF24)),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: LayoutBuilder(
                                  builder: (ctx, box) {
                                    final padSize = Size(box.maxWidth, 120);
                                    return GestureDetector(
                                      onTap: () => _sendZeroDelay(
                                        _mouseMode ? 'action=mouse_click' : 'action=touch&x=0.5&y=0.5',
                                      ),
                                      onPanUpdate: _mouseMode ? (d) => _handleMousePanUpdate(d, padSize) : null,
                                      onVerticalDragEnd: !_mouseMode
                                          ? (d) {
                                              final v = d.primaryVelocity ?? 0;
                                              if (v < -180) {
                                                _sendZeroDelay('action=swipe&x1=0.5&y1=0.75&x2=0.5&y2=0.25');
                                              } else if (v > 180) {
                                                _sendZeroDelay('action=swipe&x1=0.5&y1=0.25&x2=0.5&y2=0.75');
                                              }
                                            }
                                          : null,
                                      onHorizontalDragEnd: !_mouseMode
                                          ? (d) {
                                              final v = d.primaryVelocity ?? 0;
                                              if (v < -180) {
                                                _sendZeroDelay('action=swipe&x1=0.8&y1=0.5&x2=0.2&y2=0.5');
                                              } else if (v > 180) {
                                                _sendZeroDelay('action=swipe&x1=0.2&y1=0.5&x2=0.8&y2=0.5');
                                              }
                                            }
                                          : null,
                                      child: Container(
                                        width: double.infinity,
                                        height: 120,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF091020),
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                            color: _mouseMode ? const Color(0xFF38BDF8) : const Color(0xFF334155),
                                            width: _mouseMode ? 1.8 : 1.0,
                                          ),
                                        ),
                                        child: Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                _mouseMode ? Icons.mouse : Icons.touch_app,
                                                color: const Color(0xFF38BDF8),
                                                size: 28,
                                              ),
                                              const SizedBox(height: 6),
                                              Text(
                                                _mouseMode
                                                    ? 'Slide for Mouse Pointer • Tap to Click'
                                                    : 'Swipe / Drag • Tap to Select',
                                                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5),
                                                textAlign: TextAlign.center,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              // Dedicated Scroll Wheel Strip (works in BOTH Mouse & Touch modes)
                              GestureDetector(
                                onVerticalDragEnd: (d) {
                                  final v = d.primaryVelocity ?? 0;
                                  if (v < -60) {
                                    _sendZeroDelay('action=swipe&x1=0.5&y1=0.78&x2=0.5&y2=0.22');
                                  } else if (v > 60) {
                                    _sendZeroDelay('action=swipe&x1=0.5&y1=0.22&x2=0.5&y2=0.78');
                                  }
                                },
                                child: Container(
                                  width: 54,
                                  height: 120,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF091020),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFF38BDF8), width: 1.4),
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                                    children: [
                                      InkWell(
                                        onTap: () => _sendZeroDelay('action=swipe&x1=0.5&y1=0.3&x2=0.5&y2=0.75'),
                                        child: const Icon(Icons.keyboard_arrow_up, color: Color(0xFF38BDF8), size: 22),
                                      ),
                                      const Text(
                                        'SCROLL',
                                        style: TextStyle(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF7DD3FC),
                                          letterSpacing: 0.6,
                                        ),
                                      ),
                                      InkWell(
                                        onTap: () => _sendZeroDelay('action=swipe&x1=0.5&y1=0.75&x2=0.5&y2=0.3'),
                                        child: const Icon(Icons.keyboard_arrow_down, color: Color(0xFF38BDF8), size: 22),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: _PhoneGlowButton(
                                  icon: Icons.arrow_back_ios_new,
                                  label: 'Scroll Left',
                                  glowColor: const Color(0xFF38BDF8),
                                  compact: true,
                                  onPressed: () => _sendZeroDelay('action=swipe&x1=0.2&y1=0.5&x2=0.8&y2=0.5'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _PhoneGlowButton(
                                  icon: Icons.arrow_forward_ios,
                                  label: 'Scroll Right',
                                  glowColor: const Color(0xFF38BDF8),
                                  compact: true,
                                  onPressed: () => _sendZeroDelay('action=swipe&x1=0.8&y1=0.5&x2=0.2&y2=0.5'),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (_mouseMode) ...[
                                _PhoneGlowButton(
                                  icon: Icons.ads_click,
                                  label: 'Left Click',
                                  glowColor: const Color(0xFF38BDF8),
                                  isActive: true,
                                  compact: true,
                                  onPressed: () => _sendZeroDelay('action=mouse_click'),
                                ),
                                _PhoneGlowButton(
                                  icon: Icons.arrow_upward,
                                  label: 'Scroll Up',
                                  glowColor: const Color(0xFF60A5FA),
                                  compact: true,
                                  onPressed: () => _sendZeroDelay('action=swipe&x1=0.5&y1=0.35&x2=0.5&y2=0.75'),
                                ),
                                _PhoneGlowButton(
                                  icon: Icons.arrow_downward,
                                  label: 'Scroll Dn',
                                  glowColor: const Color(0xFF60A5FA),
                                  compact: true,
                                  onPressed: () => _sendZeroDelay('action=swipe&x1=0.5&y1=0.75&x2=0.5&y2=0.35'),
                                ),
                              ],
                              _PhoneGlowButton(
                                icon: Icons.arrow_back,
                                label: 'Back',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=back'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.home,
                                label: 'Home',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=home'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.keyboard_arrow_up,
                                label: 'Up',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=up'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.keyboard_arrow_down,
                                label: 'Down',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=down'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.keyboard_arrow_left,
                                label: 'Left',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=left'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.keyboard_arrow_right,
                                label: 'Right',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=right'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.radio_button_checked,
                                label: 'OK',
                                glowColor: const Color(0xFF22C55E),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=ok'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          // Media & Volume Bar
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _PhoneGlowButton(
                                icon: Icons.skip_previous,
                                label: 'Prev',
                                glowColor: const Color(0xFFA855F7),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=media_prev'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.play_arrow,
                                label: 'Play/Pause',
                                glowColor: const Color(0xFFA855F7),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=play_pause'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.skip_next,
                                label: 'Next',
                                glowColor: const Color(0xFFA855F7),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=media_next'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.volume_down,
                                label: 'Vol-',
                                glowColor: const Color(0xFF2DD4BF),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=vol_down'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.volume_mute,
                                label: 'Mute',
                                glowColor: const Color(0xFFF59E0B),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=mute'),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.volume_up,
                                label: 'Vol+',
                                glowColor: const Color(0xFF2DD4BF),
                                compact: true,
                                onPressed: () => _sendZeroDelay('action=key&code=vol_up'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // AI Safety & Timer Card
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFF111A2E),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFF1E293B)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'AI Safety: $_safetyScore / 100',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        color: _locked
                                            ? const Color(0xFFF87171)
                                            : (_safetyScore >= 75
                                                ? const Color(0xFF22C55E)
                                                : const Color(0xFFFBBF24)),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      _aiSummary,
                                      style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              _PhoneSafetyGauge(score: _safetyScore),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              _MiniStat(label: 'Eye Strain', value: _eyeStrainRisk),
                              _MiniStat(label: 'Brightness', value: '$_brightnessPct%'),
                              _MiniStat(label: 'Blue Light', value: '$_blueLightPct%'),
                              _MiniStat(label: 'Watched', value: '${_watchedSeconds ~/ 60}m'),
                              _MiniStat(label: 'Scene Cuts', value: '$_rapidSceneChanges'),
                              if (_bedtimeAlert)
                                const _MiniStat(label: 'Bedtime', value: 'ALERT', highlight: Color(0xFFF87171)),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'TV Timer: $timerLabel',
                            style: const TextStyle(
                              color: Color(0xFFFBBF24),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (_timerRemainingSec > 0) ...[
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: progress,
                                minHeight: 7,
                                backgroundColor: const Color(0xFF091020),
                                valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFFBBF24)),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    const Text(
                      'TV Lock, Timers & Box Power',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _PhoneGlowButton(
                          icon: Icons.timer,
                          label: '15m',
                          glowColor: const Color(0xFFF59E0B),
                          compact: true,
                          onPressed: () => _sendCommand('action=timer&minutes=15', '15m timer sent'),
                        ),
                        _PhoneGlowButton(
                          icon: Icons.timer,
                          label: '30m',
                          glowColor: const Color(0xFFF59E0B),
                          compact: true,
                          onPressed: () => _sendCommand('action=timer&minutes=30', '30m timer sent'),
                        ),
                        _PhoneGlowButton(
                          icon: Icons.timer,
                          label: '45m',
                          glowColor: const Color(0xFFF59E0B),
                          compact: true,
                          onPressed: () => _sendCommand('action=timer&minutes=45', '45m timer sent'),
                        ),
                        _PhoneGlowButton(
                          icon: Icons.tune,
                          label: 'Custom',
                          glowColor: const Color(0xFFF59E0B),
                          compact: true,
                          onPressed: _showCustomTimerDialog,
                        ),
                        _PhoneGlowButton(
                          icon: Icons.add_alarm,
                          label: '+5m',
                          glowColor: const Color(0xFF38BDF8),
                          compact: true,
                          onPressed: () => _sendCommand('action=add_time&minutes=5', '+5m bonus added'),
                        ),
                        _PhoneGlowButton(
                          icon: Icons.clear,
                          label: 'Clear',
                          glowColor: const Color(0xFF94A3B8),
                          compact: true,
                          onPressed: () => _sendCommand('action=cancel_timer', 'Timer cleared'),
                        ),
                        _PhoneGlowButton(
                          icon: Icons.bedtime,
                          label: 'Limits',
                          glowColor: const Color(0xFF818CF8),
                          compact: true,
                          onPressed: _connected ? _showSettingsDialog : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _PhoneGlowButton(
                            icon: Icons.lock,
                            label: 'Lock TV',
                            glowColor: const Color(0xFFEF4444),
                            isActive: _locked,
                            onPressed: () => _sendCommand('action=stop', 'TV Locked by parent'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PhoneGlowButton(
                            icon: Icons.lock_open,
                            label: 'Unlock TV',
                            glowColor: const Color(0xFF22C55E),
                            isActive: !_locked && _connected,
                            onPressed: () => _sendCommand('action=start', 'TV Unlocked by parent'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PhoneGlowButton(
                            icon: Icons.power_settings_new,
                            label: 'Power Off Box',
                            glowColor: const Color(0xFFF43F5E),
                            onPressed: _connected ? _confirmPowerOffTv : null,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Send Message to TV',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                        Row(
                          children: [
                            const Text('Speak Aloud', style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
                            Switch(
                              value: _speakMessage,
                              onChanged: (v) => setState(() => _speakMessage = v),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _messageController,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: const Color(0xFF111A2E),
                              hintText: 'Type message for kids...',
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: const BorderSide(color: Color(0xFF1E293B)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _PhoneGlowButton(
                          icon: Icons.send,
                          label: 'Send',
                          glowColor: const Color(0xFFA855F7),
                          onPressed: () {
                            _sendMessageText(_messageController.text);
                            _messageController.clear();
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 8,
                      childAspectRatio: 3.1,
                      children: [
                        for (final preset in const [
                          'Eye break! Rest 5 minutes.',
                          'Dinner is ready!',
                          '5 minutes left!',
                          'Bedtime soon!',
                        ])
                          _PhoneGlowButton(
                            icon: Icons.campaign,
                            label: preset,
                            glowColor: const Color(0xFF6366F1),
                            compact: true,
                            onPressed: () => _sendMessageText(preset),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Gemini AI Agent Card
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: widget.isDark ? const Color(0xFF111A2E) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFF6366F1), width: 1.5),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.auto_awesome, color: Color(0xFFA5B4FC), size: 22),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  'Gemini AI Agent (Voice)',
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                                ),
                              ),
                              DropdownButton<String>(
                                value: ['gemini-3.6-flash', 'gemini-2.5-flash', 'gemini-2.0-flash']
                                        .contains(_geminiModel)
                                    ? _geminiModel
                                    : 'gemini-3.6-flash',
                                underline: const SizedBox.shrink(),
                                items: const [
                                  DropdownMenuItem(
                                    value: 'gemini-3.6-flash',
                                    child: Text('Gemini 3.6 Flash', style: TextStyle(fontSize: 12)),
                                  ),
                                  DropdownMenuItem(
                                    value: 'gemini-2.5-flash',
                                    child: Text('Gemini 2.5 Flash', style: TextStyle(fontSize: 12)),
                                  ),
                                  DropdownMenuItem(
                                    value: 'gemini-2.0-flash',
                                    child: Text('Gemini 2.0 Flash', style: TextStyle(fontSize: 12)),
                                  ),
                                ],
                                onChanged: (v) {
                                  if (v != null) {
                                    setState(() => _geminiModel = v);
                                    _savePref('gemini_model', v);
                                  }
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: widget.isDark ? const Color(0xFF091020) : const Color(0xFFF0F9FF),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Forecast: $_aiRiskForecast',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF818CF8),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Coach: $_aiRecommendation',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: widget.isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
                                  ),
                                ),
                              ],
                            ),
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
                                    fillColor: widget.isDark ? const Color(0xFF091020) : const Color(0xFFF1F5F9),
                                    hintText: 'Paste Gemini 3.6 Flash API Key (AIza...)',
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _PhoneGlowButton(
                                icon: Icons.save,
                                label: 'Save',
                                glowColor: const Color(0xFF6366F1),
                                compact: true,
                                onPressed: () {
                                  if (_rememberGeminiKey) {
                                    _savePref('gemini_api_key', _geminiKeyController.text.trim());
                                  } else {
                                    _savePref('gemini_api_key', '');
                                  }
                                  _savePref('gemini_model', _geminiModel);
                                  _showSnack('Gemini API key & model saved');
                                },
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              Checkbox(
                                value: _rememberGeminiKey,
                                onChanged: (v) {
                                  final next = v ?? true;
                                  setState(() => _rememberGeminiKey = next);
                                  _savePref('remember_gemini_key', next ? '1' : '0');
                                  if (!next) {
                                    _savePref('gemini_api_key', '');
                                  } else if (_geminiKeyController.text.trim().isNotEmpty) {
                                    _savePref('gemini_api_key', _geminiKeyController.text.trim());
                                  }
                                },
                              ),
                              const Expanded(
                                child: Text(
                                  'Remember API Key on this phone',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: () {
                                  final next = !_autoEyeCare;
                                  setState(() => _autoEyeCare = next);
                                  _sendCommand(
                                    'action=auto_eye_care&enabled=${next ? 1 : 0}',
                                    'AI Auto Eye-Care ${next ? 'ON' : 'OFF'}',
                                  );
                                },
                                icon: Icon(
                                  Icons.visibility,
                                  size: 16,
                                  color: _autoEyeCare ? const Color(0xFF22C55E) : const Color(0xFF64748B),
                                ),
                                label: Text(
                                  _autoEyeCare ? 'Auto Eye-Care' : 'Manual',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _geminiPromptController,
                                  decoration: InputDecoration(
                                    filled: true,
                                    fillColor: widget.isDark ? const Color(0xFF091020) : const Color(0xFFF1F5F9),
                                    hintText: 'Speak or ask AI: "Lock TV", "15m timer"...',
                                    isDense: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              _PhoneGlowButton(
                                icon: _listeningVoice ? Icons.mic : Icons.mic_none,
                                label: 'Mic',
                                glowColor: const Color(0xFF22C55E),
                                isActive: _listeningVoice,
                                compact: true,
                                onPressed: _startVoiceAiCommand,
                              ),
                              const SizedBox(width: 6),
                              _PhoneGlowButton(
                                icon: Icons.psychology,
                                label: _geminiBusy ? '...' : 'Ask',
                                glowColor: const Color(0xFF818CF8),
                                isActive: _geminiBusy,
                                compact: true,
                                onPressed: _geminiBusy
                                    ? null
                                    : () {
                                        final p = _geminiPromptController.text;
                                        _askGemini(customPrompt: p.isEmpty ? null : p);
                                      },
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _PhoneGlowButton(
                                icon: Icons.verified_user,
                                label: 'Safety Check',
                                glowColor: const Color(0xFF22C55E),
                                compact: true,
                                onPressed: () => _askGemini(
                                  customPrompt:
                                      'Is what is currently shown on the TV kid-safe? Reply in 2 short sentences with a Safe / Caution / Lock verdict.',
                                ),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.remove_red_eye,
                                label: 'Eye Coach',
                                glowColor: const Color(0xFF38BDF8),
                                compact: true,
                                onPressed: () => _askGemini(
                                  customPrompt:
                                      'Based on brightness $_brightnessPct%, blue light $_blueLightPct%, and ${_watchedSeconds ~/ 60} min watched, give 1 short eye-health tip.',
                                ),
                              ),
                              _PhoneGlowButton(
                                icon: Icons.bedtime,
                                label: 'Bedtime Ready',
                                glowColor: const Color(0xFFF59E0B),
                                compact: true,
                                onPressed: () => _askGemini(
                                  customPrompt:
                                      'Should we wind down TV viewing right now? Give a friendly bedtime recommendation in 2 short sentences.',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: widget.isDark ? const Color(0xFF091020) : const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _geminiReply,
                              style: TextStyle(
                                color: widget.isDark ? const Color(0xFFE2E8F0) : const Color(0xFF0F172A),
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    const Text(
                      'Activity Log',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF091020),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFF1E293B)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _logs
                            .take(6)
                            .map(
                              (e) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Text(
                                  e,
                                  style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ],
                ),
              ),

              if (_floatingWindow && _connected)
                Positioned(
                  left: _pipOffset.dx,
                  top: _pipOffset.dy,
                  child: GestureDetector(
                    onPanUpdate: (d) {
                      setState(() {
                        _pipOffset = Offset(
                          (_pipOffset.dx + d.delta.dx).clamp(0.0, 260.0),
                          (_pipOffset.dy + d.delta.dy).clamp(0.0, 560.0),
                        );
                      });
                    },
                    child: Material(
                      elevation: 10,
                      borderRadius: BorderRadius.circular(12),
                      color: Colors.black,
                      child: Container(
                        width: 196,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFF38BDF8), width: 1.5),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
                              blurRadius: 14,
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: const BoxDecoration(
                                color: Color(0xFF111A2E),
                                borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
                              ),
                              child: Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      'TV Window',
                                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                  GestureDetector(
                                    onTap: () => setState(() => _floatingWindow = false),
                                    child: const Icon(Icons.close, size: 15),
                                  ),
                                ],
                              ),
                            ),
                            AspectRatio(
                              aspectRatio: 16 / 9,
                              child: ClipRRect(
                                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(10)),
                                child: ValueListenableBuilder<Uint8List?>(
                                  valueListenable: _frameNotifier,
                                  builder: (_, bytes, _) => bytes != null
                                      ? Image.memory(bytes, gaplessPlayback: true, fit: BoxFit.contain)
                                      : const Center(
                                          child: Text('No frame', style: TextStyle(fontSize: 10)),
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
      ),
    );
  }
}

class _PhoneGlowButton extends StatefulWidget {
  const _PhoneGlowButton({
    required this.icon,
    required this.label,
    required this.glowColor,
    required this.onPressed,
    this.isActive = false,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final Color glowColor;
  final VoidCallback? onPressed;
  final bool isActive;
  final bool compact;

  @override
  State<_PhoneGlowButton> createState() => _PhoneGlowButtonState();
}

class _PhoneGlowButtonState extends State<_PhoneGlowButton>
    with SingleTickerProviderStateMixin {
  bool _focused = false;
  bool _pressed = false;
  late final AnimationController _bubbleCtrl;

  @override
  void initState() {
    super.initState();
    _bubbleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
  }

  @override
  void dispose() {
    _bubbleCtrl.dispose();
    super.dispose();
  }

  void _handleTap() {
    if (widget.onPressed == null) return;
    _bubbleCtrl.forward(from: 0);
    widget.onPressed!.call();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final disabled = widget.onPressed == null;
    final highlighted = !disabled && (_focused || _pressed || widget.isActive);
    final borderColor = disabled
        ? (isDark ? const Color(0xFF1E293B) : const Color(0xFFCBD5E1))
        : (highlighted ? widget.glowColor : widget.glowColor.withValues(alpha: 0.45));
    final fgColor = disabled
        ? const Color(0xFF64748B)
        : (isDark ? Colors.white : const Color(0xFF0F172A));

    return Focus(
      onFocusChange: (f) => setState(() => _focused = f),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: disabled
              ? (isDark ? const Color(0xFF111A2E) : const Color(0xFFE2E8F0)).withValues(alpha: 0.5)
              : (highlighted
                  ? widget.glowColor.withValues(alpha: isDark ? 0.24 : 0.16)
                  : (isDark ? const Color(0xFF152036) : Colors.white)),
          border: Border.all(
            color: borderColor,
            width: highlighted ? 2.2 : 1.1,
          ),
          boxShadow: highlighted
              ? [
                  BoxShadow(
                    color: widget.glowColor.withValues(alpha: _pressed || _focused ? 0.6 : 0.35),
                    blurRadius: _pressed || _focused ? 16 : 10,
                    spreadRadius: _pressed || _focused ? 1 : 0,
                  ),
                ]
              : const [],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _bubbleCtrl,
                    builder: (_, _) {
                      final t = _bubbleCtrl.value;
                      if (t <= 0 || t >= 1) return const SizedBox.shrink();
                      return Center(
                        child: Transform.scale(
                          scale: 0.3 + t * 2.2,
                          child: Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: widget.glowColor.withValues(alpha: (1 - t) * 0.42),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: (1 - t) * 0.6),
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              InkWell(
                onTap: disabled ? null : _handleTap,
                onHighlightChanged: (h) => setState(() => _pressed = h),
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: widget.compact ? 10 : 14,
                    vertical: widget.compact ? 8 : 11,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        widget.icon,
                        size: widget.compact ? 16 : 18,
                        color: fgColor,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: widget.compact ? 11 : 13,
                            fontWeight: FontWeight.w600,
                            color: fgColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhoneOnlineLed extends StatelessWidget {
  const _PhoneOnlineLed({required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) {
    final color = online ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    return Container(
      width: 11,
      height: 11,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Colors.white.withValues(alpha: 0.75), width: 1.3),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.9),
            blurRadius: 10,
            spreadRadius: 2.5,
          ),
        ],
      ),
    );
  }
}

class _PhoneSafetyGauge extends StatelessWidget {
  const _PhoneSafetyGauge({required this.score});
  final int score;

  @override
  Widget build(BuildContext context) {
    final color = score >= 75
        ? const Color(0xFF22C55E)
        : (score >= 50 ? const Color(0xFFF59E0B) : const Color(0xFFEF4444));
    return SizedBox(
      width: 58,
      height: 58,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(
            value: (score / 100).clamp(0.0, 1.0),
            strokeWidth: 5,
            backgroundColor: const Color(0xFF1E293B),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
          Text(
            '$score',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: color),
          ),
        ],
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value, this.highlight});

  final String label;
  final String value;
  final Color? highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF091020),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: highlight?.withValues(alpha: 0.6) ?? const Color(0xFF1E293B),
        ),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          fontSize: 11,
          color: highlight ?? const Color(0xFFE2E8F0),
        ),
      ),
    );
  }
}
