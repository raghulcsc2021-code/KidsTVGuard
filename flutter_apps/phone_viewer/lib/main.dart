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

class KidsTvGuardPhoneApp extends StatelessWidget {
  const KidsTvGuardPhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KidsTVGuard Parent',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF38BDF8),
          secondary: Color(0xFF22C55E),
        ),
      ),
      home: const PhoneViewerHomePage(),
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
  });

  final String ip;
  final int port;
  final String deviceName;
  final bool casting;
  final bool locked;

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
  PhoneMqttRelay? _mqttRelay;
  bool _streamActive = false;
  bool _useRelayMode = false;

  bool _connected = false;
  bool _reachabilityOk = false;
  bool _scanning = false;
  bool _streamPaused = false;
  bool _audioEnabled = true;
  bool _tvAudioActive = false;
  bool _remoteControlReady = false;
  bool _castingOnTv = false;
  bool _locked = false;
  bool _bedtimeAlert = false;
  bool _mouseMode = false;
  bool _directTouchOnVideo = true;
  bool _floatingWindow = false;
  bool _audioStarted = false;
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
  String _aiSummary = 'Connect to TV to see live screen cast and AI safety insights.';
  final List<String> _logs = <String>['Ready. Tap "Scan" or enter TV URL.'];
  final List<DiscoveredTv> _discoveredTvs = <DiscoveredTv>[];

  // Gemini Agent State
  String _geminiModel = 'gemini-2.5-flash';
  bool _geminiBusy = false;
  String _geminiReply = 'Save your Gemini API key above, then tap "Analyze TV Screen" or ask a question.';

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
      if (savedKey != null && savedKey.isNotEmpty) {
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
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _scanWifiForTvs() async {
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
              if (seenIps.add(ip) && mounted) {
                setState(() {
                  _discoveredTvs.add(
                    DiscoveredTv(
                      ip: ip,
                      port: (json['port'] as num?)?.toInt() ?? 8080,
                      deviceName: (json['deviceName'] as String?) ?? 'Android TV',
                      casting: (json['casting'] as bool?) ?? false,
                      locked: (json['locked'] as bool?) ?? false,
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

      await Future<void>.delayed(const Duration(seconds: 2));
      await sub.cancel();

      if (!mounted) return;
      if (_discoveredTvs.isNotEmpty) {
        _urlController.text = _discoveredTvs.first.url;
        _addLog('Found ${_discoveredTvs.length} TV(s). Selected ${_discoveredTvs.first.url}');
      } else {
        _addLog('No TVs responded to scan. Check TV Guard is running on same Wi-Fi.');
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
    _addLog('Connecting to $url ...');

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

  Future<void> _startAudio() async {
    if (!_connected || !_audioEnabled) return;
    try {
      _audioStarted = true;
      await _nativeChannel.invokeMethod('startAudio', {'url': '$_baseUrl/audio'});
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
    _streamSub?.cancel();
    _streamSub = null;
    _streamClient?.close(force: true);
    _streamClient = null;
  }

  Future<void> _startMjpegStream() async {
    if (!_connected || _streamPaused || _streamActive) return;
    _streamActive = true;
    final url = '$_baseUrl/stream';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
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

          while (true) {
            if (soiIndex == null) {
              var found = -1;
              for (int i = 0; i < buffer.length - 1; i++) {
                if (buffer[i] == 0xFF && buffer[i + 1] == 0xD8) {
                  found = i;
                  break;
                }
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

            int eoiIndex = -1;
            for (int i = soiIndex! + 2; i < buffer.length - 1; i++) {
              if (buffer[i] == 0xFF && buffer[i + 1] == 0xD9) {
                eoiIndex = i + 2;
                break;
              }
            }

            if (eoiIndex == -1) {
              break;
            }

            final frameBytes = Uint8List.fromList(buffer.sublist(0, eoiIndex));
            buffer.removeRange(0, eoiIndex);
            soiIndex = null;

            _lastFrameAt = DateTime.now();
            _framesInWindow++;
            _frameNotifier.value = frameBytes;
          }
        },
        onError: (_) {
          _stopMjpegStream();
        },
        onDone: () {
          _stopMjpegStream();
        },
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
    final room = (data['roomCode'] as String?) ?? '';
    if (room.isNotEmpty && _roomCodeController.text.trim().isEmpty) {
      _roomCodeController.text = room;
      _savePref('last_room_code', room);
    } else if (room.isNotEmpty) {
      _savePref('last_room_code', room);
    }
    setState(() {
      _reachabilityOk = true;
      _castingOnTv = (data['casting'] as bool?) ?? false;
      _tvAudioActive = audioNow;
      _remoteControlReady = (data['remoteControlReady'] as bool?) ?? false;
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
      _deviceName = (data['deviceName'] as String?) ?? _deviceName;
      _bedtimeStartHour = (data['bedtimeStartHour'] as num?)?.toInt() ?? _bedtimeStartHour;
      _bedtimeEndHour = (data['bedtimeEndHour'] as num?)?.toInt() ?? _bedtimeEndHour;
      _dailyLimitMin = (data['dailyLimitMin'] as num?)?.toInt() ?? _dailyLimitMin;
      _aiSummary = (data['summary'] as String?) ?? _aiSummary;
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
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/status'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final data = jsonDecode(body) as Map<String, dynamic>;
      _applyStatusMap(data);
    } catch (_) {
      if (mounted && _reachabilityOk) {
        setState(() => _reachabilityOk = false);
      }
    } finally {
      client.close();
    }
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

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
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
    _sendCommand('action=message&text=$encoded', 'Message sent: "$clean"');
  }

  void _sendTapOnVideo(TapDownDetails details, BoxConstraints constraints) {
    if (!_connected || !_directTouchOnVideo) return;
    final nx = (details.localPosition.dx / constraints.maxWidth).clamp(0.01, 0.99);
    final ny = (details.localPosition.dy / constraints.maxHeight).clamp(0.01, 0.99);
    _sendCommand(
      'action=touch&x=${nx.toStringAsFixed(3)}&y=${ny.toStringAsFixed(3)}',
      'Tap (${(nx * 100).round()}%, ${(ny * 100).round()}%)',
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
      _sendCommand('action=mouse_move&dx=$dx&dy=$dy', 'Mouse move', silent: true);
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
    await _savePref('gemini_api_key', apiKey);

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
          backgroundColor: const Color(0xFF1E293B),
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
          backgroundColor: const Color(0xFF1E293B),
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
                    // Bottom swipe-up hit target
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
                            color: const Color(0xCC0F172A),
                            borderRadius: BorderRadius.circular(28),
                            border: Border.all(color: const Color(0xFF334155)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '$_deviceName • Tap screen to control TV',
                                  style: const TextStyle(fontSize: 12, color: Colors.white),
                                  overflow: TextOverflow.ellipsis,
                                ),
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
                                  _sendCommand('action=key&code=back', 'Back', silent: true);
                                  revealControls();
                                },
                                icon: const Icon(Icons.arrow_back),
                              ),
                              IconButton(
                                onPressed: () {
                                  _sendCommand('action=key&code=home', 'Home', silent: true);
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
      body: SafeArea(
        child: Stack(
          children: [
            SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.shield_moon_outlined, color: Color(0xFF38BDF8), size: 28),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'KidsTVGuard Parent',
                          style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                        ),
                        Text(
                          'Screen + Audio Cast • Touch/Mouse Remote • Gemini AI',
                          style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _connected ? _showSettingsDialog : null,
                    icon: const Icon(Icons.tune),
                    tooltip: 'Bedtime & Limits',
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
                    fillColor: const Color(0xFF1E293B),
                    hintText: 'Enter 6-digit Room Code shown on TV',
                    prefixIcon: const Icon(Icons.key, size: 18),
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
                      icon: _scanning
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi_find, size: 18),
                      label: const Text('Scan'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF334155),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      ),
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
                          label: Text('${tv.deviceName} (${tv.ip})'),
                          avatar: Icon(
                            tv.casting ? Icons.cast_connected : Icons.tv,
                            size: 16,
                            color: const Color(0xFF38BDF8),
                          ),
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
                      label: Text(
                        'Use Remote: $_remoteUrl',
                        style: const TextStyle(fontSize: 12),
                      ),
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
                    if (_connected && !_castingOnTv)
                      ActionChip(
                        avatar: const Icon(Icons.cast, size: 16, color: Color(0xFF38BDF8)),
                        label: const Text('Request TV Cast', style: TextStyle(fontSize: 12)),
                        onPressed: () =>
                            _sendCommand('action=request_cast', 'Requested screen cast on TV'),
                      ),
                  ],
                ),
              ] else if (_connected && !_castingOnTv) ...[
                const SizedBox(height: 8),
                ActionChip(
                  avatar: const Icon(Icons.cast, size: 16, color: Color(0xFF38BDF8)),
                  label: const Text('Request TV Cast', style: TextStyle(fontSize: 12)),
                  onPressed: () =>
                      _sendCommand('action=request_cast', 'Requested screen cast on TV'),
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
              // Live TV Screen + Audio Cast Preview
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
                                      ? '$_deviceName • $_fps FPS • ${_tvAudioActive && _audioEnabled ? 'Audio ON' : 'Audio OFF'}'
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
                              tooltip: 'Separate Floating TV Window',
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
                                            ? 'Waiting for TV screen frames...'
                                            : 'Tap "Connect Live" to mirror TV screen & audio',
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
                                          'Requested screen cast on TV',
                                        ),
                                        icon: const Icon(Icons.cast_connected, size: 18),
                                        label: const Text('Tap to Request TV Cast'),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: const Color(0xFF0284C7),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 10,
                                          ),
                                        ),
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
              // Stream quality & direct touch
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Quality:', style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
                  for (final lvl in ['low', 'medium', 'high'])
                    ChoiceChip(
                      label: Text(lvl.toUpperCase(), style: const TextStyle(fontSize: 11)),
                      selected: _quality == lvl,
                      onSelected: (_) {
                        setState(() => _quality = lvl);
                        _sendCommand('action=quality&level=$lvl', 'Quality set to $lvl');
                      },
                    ),
                  FilterChip(
                    label: const Text('Tap Video', style: TextStyle(fontSize: 11)),
                    selected: _directTouchOnVideo,
                    onSelected: (v) => setState(() => _directTouchOnVideo = v),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Remote Control: Touchpad & Mouse Mode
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
                          'TV Remote (${_mouseMode ? 'Mouse Mode' : 'Touch / Swipe Mode'})',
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
                        'Enable "Touch/Mouse" in TV Client Accessibility Settings to inject touches.',
                        style: TextStyle(fontSize: 11, color: Color(0xFFFBBF24)),
                      ),
                    ],
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (ctx, box) {
                        final padSize = Size(box.maxWidth, 120);
                        return GestureDetector(
                          onTap: () => _sendCommand(
                            _mouseMode ? 'action=mouse_click' : 'action=touch&x=0.5&y=0.5',
                            _mouseMode ? 'Mouse Click' : 'Center Tap',
                            silent: true,
                          ),
                          onPanUpdate: _mouseMode ? (d) => _handleMousePanUpdate(d, padSize) : null,
                          onVerticalDragEnd: !_mouseMode
                              ? (d) {
                                  final v = d.primaryVelocity ?? 0;
                                  if (v < -200) {
                                    _sendCommand('action=swipe&x1=0.5&y1=0.75&x2=0.5&y2=0.25', 'Swipe Up', silent: true);
                                  } else if (v > 200) {
                                    _sendCommand('action=swipe&x1=0.5&y1=0.25&x2=0.5&y2=0.75', 'Swipe Down', silent: true);
                                  }
                                }
                              : null,
                          onHorizontalDragEnd: !_mouseMode
                              ? (d) {
                                  final v = d.primaryVelocity ?? 0;
                                  if (v < -200) {
                                    _sendCommand('action=swipe&x1=0.8&y1=0.5&x2=0.2&y2=0.5', 'Swipe Left', silent: true);
                                  } else if (v > 200) {
                                    _sendCommand('action=swipe&x1=0.2&y1=0.5&x2=0.8&y2=0.5', 'Swipe Right', silent: true);
                                  }
                                }
                              : null,
                          child: Container(
                            width: double.infinity,
                            height: 120,
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: const Color(0xFF334155)),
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
                                        ? 'Drag to move TV mouse cursor • Tap to Click'
                                        : 'Swipe Up/Down/Left/Right • Tap to Select',
                                    style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (_mouseMode)
                          ElevatedButton.icon(
                            onPressed: () => _sendCommand('action=mouse_click', 'Mouse Click'),
                            icon: const Icon(Icons.ads_click, size: 16),
                            label: const Text('Left Click'),
                            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7)),
                          ),
                        OutlinedButton.icon(
                          onPressed: () => _sendCommand('action=key&code=back', 'Back'),
                          icon: const Icon(Icons.arrow_back, size: 16),
                          label: const Text('Back'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _sendCommand('action=key&code=home', 'Home'),
                          icon: const Icon(Icons.home, size: 16),
                          label: const Text('Home'),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=up', 'Up'),
                          child: const Icon(Icons.keyboard_arrow_up, size: 18),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=down', 'Down'),
                          child: const Icon(Icons.keyboard_arrow_down, size: 18),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=left', 'Left'),
                          child: const Icon(Icons.keyboard_arrow_left, size: 18),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=right', 'Right'),
                          child: const Icon(Icons.keyboard_arrow_right, size: 18),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=vol_down', 'Vol -'),
                          child: const Icon(Icons.volume_down, size: 18),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=mute', 'Mute'),
                          child: const Icon(Icons.volume_mute, size: 18),
                        ),
                        OutlinedButton(
                          onPressed: () => _sendCommand('action=key&code=vol_up', 'Vol +'),
                          child: const Icon(Icons.volume_up, size: 18),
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
                        if (_bedtimeAlert)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0x33EF4444),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'BEDTIME ALERT',
                              style: TextStyle(
                                color: Color(0xFFF87171),
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(_aiSummary, style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      children: [
                        _MiniStat(label: 'Eye Strain', value: _eyeStrainRisk),
                        _MiniStat(label: 'Brightness', value: '$_brightnessPct%'),
                        _MiniStat(label: 'Blue Light', value: '$_blueLightPct%'),
                        _MiniStat(label: 'Watched', value: '${_watchedSeconds ~/ 60}m'),
                        _MiniStat(label: 'Scene Cuts', value: '$_rapidSceneChanges'),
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
                          backgroundColor: const Color(0xFF0F172A),
                          valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFFBBF24)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'TV Lock & Timer Controls',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton(
                    onPressed: () => _sendCommand('action=timer&minutes=15', '15m timer sent'),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                    child: const Text('15m'),
                  ),
                  ElevatedButton(
                    onPressed: () => _sendCommand('action=timer&minutes=30', '30m timer sent'),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                    child: const Text('30m'),
                  ),
                  ElevatedButton(
                    onPressed: () => _sendCommand('action=timer&minutes=45', '45m timer sent'),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                    child: const Text('45m'),
                  ),
                  ElevatedButton(
                    onPressed: _showCustomTimerDialog,
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFB45309)),
                    child: const Text('Custom'),
                  ),
                  ElevatedButton(
                    onPressed: () => _sendCommand('action=add_time&minutes=5', '+5m bonus added'),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7)),
                    child: const Text('+5m Bonus'),
                  ),
                  ElevatedButton(
                    onPressed: () => _sendCommand('action=cancel_timer', 'Timer cleared'),
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF475569)),
                    child: const Text('Clear Timer'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _sendCommand('action=stop', 'TV Locked by parent'),
                      icon: const Icon(Icons.lock),
                      label: const Text('Lock TV Now'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _sendCommand('action=start', 'TV Unlocked by parent'),
                      icon: const Icon(Icons.lock_open),
                      label: const Text('Unlock TV'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                'Send Message to TV',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _messageController,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: const Color(0xFF1E293B),
                        hintText: 'Type message for kids...',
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
                    ElevatedButton.icon(
                      onPressed: () => _sendMessageText(preset),
                      icon: const Icon(Icons.send, size: 14),
                      label: Text(
                        preset,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF334155),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              // Gemini AI Agent Card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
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
                        const Icon(Icons.auto_awesome, color: Color(0xFFA5B4FC), size: 22),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Gemini AI Guard Agent',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                        ),
                        DropdownButton<String>(
                          value: _geminiModel,
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(
                              value: 'gemini-2.5-flash',
                              child: Text('gemini-2.5-flash', style: TextStyle(fontSize: 12)),
                            ),
                            DropdownMenuItem(
                              value: 'gemini-2.0-flash',
                              child: Text('gemini-2.0-flash', style: TextStyle(fontSize: 12)),
                            ),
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
                              hintText: 'Paste Gemini API Key (AIza...)',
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
                            _showSnack('Gemini API key saved');
                          },
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF4F46E5)),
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
                              hintText: 'Ask Gemini about what is on TV...',
                              isDense: true,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          onPressed: _geminiBusy
                              ? null
                              : () {
                                  final p = _geminiPromptController.text;
                                  _askGemini(customPrompt: p.isEmpty ? null : p);
                                },
                          icon: _geminiBusy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.psychology, size: 18),
                          label: const Text('Analyze'),
                          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF6366F1)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _geminiReply,
                        style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 13),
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
                  color: const Color(0xFF0B1120),
                  borderRadius: BorderRadius.circular(10),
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
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: const BoxDecoration(
                              color: Color(0xFF1E293B),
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
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '$label: $value',
        style: const TextStyle(fontSize: 11, color: Color(0xFFE2E8F0)),
      ),
    );
  }
}
