import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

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
  final TextEditingController _urlController =
      TextEditingController(text: 'http://192.168.1.50:8080');
  final TextEditingController _messageController = TextEditingController();

  Timer? _pollTimer;
  Timer? _countdownTimer;
  Timer? _fpsTimer;
  HttpClient? _streamClient;
  StreamSubscription<List<int>>? _streamSub;
  bool _streamActive = false;

  bool _connected = false;
  bool _reachabilityOk = false;
  bool _scanning = false;
  bool _streamPaused = false;
  bool _castingOnTv = false;
  bool _locked = false;
  bool _bedtimeAlert = false;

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
  bool _upnpMapped = false;
  String _portForwardStatus = '';
  String _eyeStrainRisk = 'LOW';
  String _quality = 'medium';
  String _aiSummary = 'Connect to TV to see live screen cast and AI safety insights.';
  final List<String> _logs = <String>['Ready. Tap "Scan Wi-Fi" or enter TV URL.'];
  final List<DiscoveredTv> _discoveredTvs = <DiscoveredTv>[];

  Uint8List? _latestFrame;
  DateTime? _lastFrameAt;

  String get _baseUrl => _urlController.text.trim().replaceAll(RegExp(r'/$'), '');

  void _addLog(String entry) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    setState(() {
      _logs.insert(0, '[$hh:$mm:$ss] $entry');
      if (_logs.length > 25) _logs.removeLast();
    });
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
    final url = _baseUrl;
    if (url.isEmpty) return;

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
  }

  void _disconnect({bool silent = false, bool updateUi = true}) {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    _fpsTimer?.cancel();
    _stopMjpegStream();
    if (!updateUi || !mounted) return;
    setState(() {
      _connected = false;
      _reachabilityOk = false;
      _fps = 0;
      _latestFrame = null;
    });
    if (!silent) _addLog('Disconnected.');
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
      ..connectionTimeout = const Duration(seconds: 5)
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

          // Prevent unbounded growth if garbage arrives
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
            if (mounted) {
              setState(() => _latestFrame = frameBytes);
            }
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
          setState(() => _latestFrame = data);
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }
  }

  Future<void> _pollStatus() async {
    if (!_connected) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/status'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final data = jsonDecode(body) as Map<String, dynamic>;

      if (!mounted) return;
      setState(() {
        _reachabilityOk = true;
        _castingOnTv = (data['casting'] as bool?) ?? false;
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
        _upnpMapped = (data['upnpMapped'] as bool?) ?? _upnpMapped;
        _portForwardStatus = (data['portForwardStatus'] as String?) ?? _portForwardStatus;
      });
    } catch (_) {
      if (mounted && _reachabilityOk) {
        setState(() => _reachabilityOk = false);
      }
    } finally {
      client.close();
    }
  }

  Future<void> _sendCommand(String query, String label) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse('$_baseUrl/command?$query'));
      final res = await req.close();
      await res.drain<void>();
      if (!mounted) return;
      if (res.statusCode < 300) {
        _addLog(label);
        _pollStatus();
      } else {
        _addLog('Failed (HTTP ${res.statusCode})');
      }
    } catch (e) {
      if (mounted) _addLog('Command error: $e');
    } finally {
      client.close();
    }
  }

  Future<void> _saveSnapshot() async {
    final bytes = _latestFrame;
    if (bytes == null) {
      _addLog('No frame available to save yet.');
      return;
    }
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final file = File('${Directory.systemTemp.path}/kidstvguard_snap_$ts.jpg');
      await file.writeAsBytes(bytes);
      _addLog('Snapshot saved: ${file.path}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Snapshot saved (${bytes.length ~/ 1024} KB)')),
        );
      }
    } catch (e) {
      _addLog('Snapshot save failed: $e');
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

  void _openFullscreenStream() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            title: Text('$_deviceName • Live Screen'),
          ),
          body: Center(
            child: _latestFrame != null
                ? InteractiveViewer(
                    child: Image.memory(
                      _latestFrame!,
                      gaplessPlayback: true,
                      fit: BoxFit.contain,
                    ),
                  )
                : const Text('Waiting for live TV frames...'),
          ),
        ),
      ),
    );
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
    _urlController.dispose();
    _messageController.dispose();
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
        child: SingleChildScrollView(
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
                          'Live TV Screen Mirror • Remote Timer • AI Guard',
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
              // Live TV Screen Cast Preview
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
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
                                      ? '$_deviceName • $_fps FPS'
                                      : 'Connecting to TV...'),
                              style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                            ),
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
                              onPressed: _openFullscreenStream,
                              icon: const Icon(Icons.fullscreen, size: 21),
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
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (_latestFrame != null)
                              Image.memory(
                                _latestFrame!,
                                gaplessPlayback: true,
                                fit: BoxFit.contain,
                              )
                            else
                              Center(
                                child: Text(
                                  _connected
                                      ? 'Waiting for TV screen frames...'
                                      : 'Tap "Connect Live" to mirror TV screen',
                                  style: const TextStyle(color: Color(0xFF64748B), fontSize: 13),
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
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Stream quality selector
              Row(
                children: [
                  const Text('Stream Quality:', style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
                  const SizedBox(width: 8),
                  for (final lvl in ['low', 'medium', 'high']) ...[
                    ChoiceChip(
                      label: Text(lvl.toUpperCase(), style: const TextStyle(fontSize: 11)),
                      selected: _quality == lvl,
                      onSelected: (_) {
                        setState(() => _quality = lvl);
                        _sendCommand('action=quality&level=$lvl', 'Quality set to $lvl');
                      },
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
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
                'TV Controls & Timer',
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
                      final text = _messageController.text.trim();
                      if (text.isEmpty) return;
                      final encoded = Uri.encodeQueryComponent(text);
                      _sendCommand('action=message&text=$encoded', 'Sent: "$text"');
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
                    'Eye break! Rest 5 minutes.',
                    'Dinner is ready!',
                    '5 minutes left!',
                    'Bedtime soon!',
                  ])
                    ActionChip(
                      label: Text(preset, style: const TextStyle(fontSize: 11)),
                      onPressed: () {
                        final encoded = Uri.encodeQueryComponent(preset);
                        _sendCommand('action=message&text=$encoded', 'Alert: "$preset"');
                      },
                    ),
                ],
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
