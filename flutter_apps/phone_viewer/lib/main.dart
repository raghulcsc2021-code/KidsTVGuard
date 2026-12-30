import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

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

class PhoneViewerHomePage extends StatefulWidget {
  const PhoneViewerHomePage({super.key});

  @override
  State<PhoneViewerHomePage> createState() => _PhoneViewerHomePageState();
}

class _PhoneViewerHomePageState extends State<PhoneViewerHomePage> {
  final TextEditingController _urlController =
      TextEditingController(text: 'http://192.168.1.50:8080');

  Timer? _pollTimer;
  bool _connected = false;
  bool _locked = false;
  int _safetyScore = 100;
  String _aiSummary = 'Connect to TV to see live AI safety insights.';
  String _timerLabel = 'No timer active';
  String _logText = 'Ready.';

  void _connect() {
    _pollTimer?.cancel();
    setState(() {
      _connected = true;
      _logText = 'Connected to ${_urlController.text.trim()}';
    });
    _pollStatus();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _pollStatus());
  }

  void _disconnect() {
    _pollTimer?.cancel();
    setState(() {
      _connected = false;
      _logText = 'Disconnected.';
    });
  }

  Future<void> _pollStatus() async {
    final baseUrl = _urlController.text.trim().replaceAll(RegExp(r'/$'), '');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.getUrl(Uri.parse('$baseUrl/status'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final data = jsonDecode(body) as Map<String, dynamic>;
      final remaining = (data['timerRemainingSec'] as num?)?.toInt() ?? 0;

      if (!mounted) return;
      setState(() {
        _safetyScore = (data['safetyScore'] as num?)?.toInt() ?? 0;
        _locked = (data['locked'] as bool?) ?? false;
        _aiSummary = (data['summary'] as String?) ?? '';
        _timerLabel = remaining > 0
            ? '${remaining ~/ 60}m ${remaining % 60}s remaining'
            : (_locked ? 'LOCKED' : 'No limit active');
      });
    } catch (_) {
    } finally {
      client.close();
    }
  }

  Future<void> _sendCommand(String query, String label) async {
    final baseUrl = _urlController.text.trim().replaceAll(RegExp(r'/$'), '');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse('$baseUrl/command?$query'));
      final res = await req.close();
      await res.drain<void>();
      if (!mounted) return;
      setState(() => _logText = res.statusCode < 300 ? label : 'Failed (HTTP ${res.statusCode})');
      _pollStatus();
    } catch (e) {
      if (!mounted) return;
      setState(() => _logText = 'Error: $e');
    } finally {
      client.close();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'KidsTVGuard Parent (Flutter)',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 2),
              const Text(
                'Remote Live Control • AI Safety Dashboard • TV Timer',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _urlController,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: const Color(0xFF1E293B),
                  hintText: 'http://<TV-IP>:8080 or relay URL',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _connect,
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7)),
                      child: const Text('Connect Live'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _connected ? _disconnect : null,
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF475569)),
                      child: const Text('Disconnect'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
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
                    Text(
                      'AI Safety Score: $_safetyScore / 100${_locked ? ' (LOCKED)' : ''}',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: _locked ? const Color(0xFFF87171) : const Color(0xFF22C55E),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(_aiSummary, style: const TextStyle(color: Color(0xFFCBD5E1))),
                    const SizedBox(height: 6),
                    Text('TV Timer: $_timerLabel',
                        style: const TextStyle(color: Color(0xFFFBBF24))),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'TV Controls & Timer',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _sendCommand('action=timer&minutes=15', '15m timer sent'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                      child: const Text('15m Timer'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _sendCommand('action=timer&minutes=30', '30m timer sent'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFD97706)),
                      child: const Text('30m Timer'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _sendCommand('action=stop', 'Stop/Lock sent'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
                      child: const Text('Stop TV'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => _sendCommand('action=start', 'Start/Unlock sent'),
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF16A34A)),
                      child: const Text('Start / Unlock TV'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () {
                        final msg = Uri.encodeQueryComponent(
                          'Eye break time! Please rest your eyes for 5 minutes.',
                        );
                        _sendCommand('action=message&text=$msg', 'Break alert sent');
                      },
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
                      child: const Text('Send Break Alert'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(_logText, style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}
