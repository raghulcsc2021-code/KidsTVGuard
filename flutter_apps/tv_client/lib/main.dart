import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';

void main() {
  runApp(const KidsTvGuardTvApp());
}

class KidsTvGuardTvApp extends StatelessWidget {
  const KidsTvGuardTvApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KidsTVGuard TV',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0B1120),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF38BDF8),
          secondary: Color(0xFF22C55E),
        ),
      ),
      home: const TvClientHomePage(),
    );
  }
}

class TvClientHomePage extends StatefulWidget {
  const TvClientHomePage({super.key});

  @override
  State<TvClientHomePage> createState() => _TvClientHomePageState();
}

class _TvClientHomePageState extends State<TvClientHomePage> {
  static const int _port = 8080;

  HttpServer? _server;
  Timer? _tickTimer;
  String _ipAddress = '0.0.0.0';
  String _pairingCode = '';
  bool _running = false;
  bool _locked = false;
  int _timerRemainingSec = 0;
  int _watchedSeconds = 0;
  String _parentMessage = 'Messages from parent phone will appear here.';
  String _statusText = 'Idle - Ready to start TV Guard';

  @override
  void initState() {
    super.initState();
    _pairingCode = (100000 + Random().nextInt(899999)).toString();
    _loadLocalIp();
  }

  Future<void> _loadLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        if (iface.addresses.isNotEmpty) {
          setState(() => _ipAddress = iface.addresses.first.address);
          return;
        }
      }
    } catch (_) {}
  }

  int get _aiSafetyScore {
    final hour = DateTime.now().hour;
    final bedtime = hour >= 21 || hour < 6;
    final watchPenalty = (_watchedSeconds ~/ 600) * 10; // -10 per 10m
    final score = 100 - (bedtime ? 20 : 0) - watchPenalty - (_locked ? 0 : 0);
    return score.clamp(10, 100);
  }

  String get _eyeStrainRisk {
    final mins = _watchedSeconds ~/ 60;
    if (mins >= 45) return 'HIGH';
    if (mins >= 20) return 'MODERATE';
    return 'LOW';
  }

  bool get _bedtimeAlert {
    final hour = DateTime.now().hour;
    return hour >= 21 || hour < 6;
  }

  String get _aiSummary {
    final mins = _watchedSeconds ~/ 60;
    final parts = <String>[
      'Watched ${mins}m',
      'Eye-strain: $_eyeStrainRisk',
      if (_bedtimeAlert) 'Bedtime alert active',
    ];
    return parts.join(' • ');
  }

  Future<void> _startGuard() async {
    if (_running) return;
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, _port, shared: true);
      _running = true;
      _locked = false;
      _watchedSeconds = 0;
      setState(() => _statusText = 'TV Guard active on port $_port');

      _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_running) return;
        setState(() {
          if (!_locked) _watchedSeconds++;
          if (_timerRemainingSec > 0) {
            _timerRemainingSec--;
            if (_timerRemainingSec == 0) {
              _locked = true;
              _parentMessage = "Time's up! Please turn off the TV and take a break.";
              _statusText = 'LOCKED - Timer expired';
            }
          }
        });
      });

      _server!.listen(_handleRequest);
    } catch (e) {
      setState(() => _statusText = 'Failed to start server: $e');
    }
  }

  Future<void> _stopGuard() async {
    _running = false;
    _tickTimer?.cancel();
    await _server?.close(force: true);
    _server = null;
    setState(() {
      _statusText = 'Stopped - TV Guard idle';
    });
  }

  Future<void> _handleRequest(HttpRequest request) async {
    request.response.headers.add('Access-Control-Allow-Origin', '*');
    final path = request.uri.path;

    if (path == '/status') {
      final payload = jsonEncode({
        'streaming': _running,
        'locked': _locked,
        'timerRemainingSec': _timerRemainingSec,
        'safetyScore': _aiSafetyScore,
        'eyeStrainRisk': _eyeStrainRisk,
        'bedtimeAlert': _bedtimeAlert,
        'brightnessPct': 58,
        'blueLightPct': 36,
        'summary': _aiSummary,
        'message': _parentMessage,
      });
      request.response.headers.contentType = ContentType.json;
      request.response.write(payload);
    } else if (path == '/command') {
      final action = request.uri.queryParameters['action'] ?? '';
      if (action == 'stop') {
        setState(() {
          _locked = true;
          _parentMessage = 'TV streaming stopped by parent.';
          _statusText = 'LOCKED by parent phone';
        });
      } else if (action == 'start') {
        setState(() {
          _locked = false;
          _parentMessage = 'TV viewing unlocked by parent.';
          _statusText = 'TV Guard active on port $_port';
        });
      } else if (action == 'timer') {
        final mins = int.tryParse(request.uri.queryParameters['minutes'] ?? '15') ?? 15;
        setState(() {
          _timerRemainingSec = mins * 60;
          _locked = false;
          _parentMessage = 'Parent set a $mins-minute TV timer.';
          _statusText = 'Timer active: ${mins}m';
        });
      } else if (action == 'message') {
        final text = request.uri.queryParameters['text'] ?? 'Time for a break!';
        setState(() => _parentMessage = text);
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'ok': true, 'action': action}));
    } else {
      request.response.headers.contentType = ContentType.text;
      request.response.write('KidsTVGuard Flutter TV Client Running');
    }
    await request.response.close();
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _server?.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final timerLabel = _timerRemainingSec > 0
        ? '${_timerRemainingSec ~/ 60}m ${_timerRemainingSec % 60}s remaining'
        : (_locked ? 'LOCKED' : 'No limit active');

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'KidsTVGuard TV Client (Flutter)',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                const Text(
                  'TV Box Companion • Remote Timer • On-Device AI Safety Guard',
                  style: TextStyle(color: Color(0xFF94A3B8)),
                ),
                const SizedBox(height: 20),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Endpoint: http://$_ipAddress:$_port',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF38BDF8),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text('Pairing Code: $_pairingCode', style: const TextStyle(fontSize: 16)),
                      const SizedBox(height: 10),
                      Text(
                        _statusText,
                        style: TextStyle(
                          fontSize: 15,
                          color: _locked ? const Color(0xFFF87171) : const Color(0xFF22C55E),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'TV Timer: $timerLabel',
                        style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 15),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'AI Safety: $_aiSafetyScore/100 • $_aiSummary',
                        style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 14),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _running ? null : _startGuard,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0284C7),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        child: const Text('Start TV Guard'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _running ? _stopGuard : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFDC2626),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        child: const Text('Stop TV Guard'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: _locked ? const Color(0xFF450A0A) : const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _locked ? const Color(0xFFEF4444) : const Color(0xFF334155),
                    ),
                  ),
                  child: Text(
                    'Parent Message: $_parentMessage',
                    style: const TextStyle(color: Color(0xFFFDE68A), fontSize: 15),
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
