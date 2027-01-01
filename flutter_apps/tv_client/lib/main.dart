import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'phone_viewer_page.dart';

void main() {
  runApp(const KidsTvGuardTvApp());
}

class KidsTvGuardTvApp extends StatelessWidget {
  const KidsTvGuardTvApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KidsTVGuard',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0B1120),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF38BDF8),
          secondary: Color(0xFF22C55E),
        ),
      ),
      home: const DualRoleShell(),
    );
  }
}

class DualRoleShell extends StatefulWidget {
  const DualRoleShell({super.key});

  @override
  State<DualRoleShell> createState() => _DualRoleShellState();
}

class _DualRoleShellState extends State<DualRoleShell> {
  static const MethodChannel _prefsChannel =
      MethodChannel('com.kidstvguard.flutter.phone_viewer/native');

  String _role = ''; // '', 'tv', 'phone'
  bool _loading = true;
  bool _rememberChoice = true;

  @override
  void initState() {
    super.initState();
    _loadSavedRole();
  }

  Future<void> _loadSavedRole() async {
    try {
      final saved = await _prefsChannel.invokeMethod<String>(
        'getPref',
        {'key': 'app_role'},
      );
      if (!mounted) return;
      if (saved == 'tv' || saved == 'phone') {
        setState(() {
          _role = saved!;
          _loading = false;
        });
        return;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() => _loading = false);
  }

  Future<void> _selectRole(String role) async {
    if (_rememberChoice) {
      try {
        await _prefsChannel.invokeMethod('savePref', {
          'key': 'app_role',
          'value': role,
        });
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _role = role);
  }

  Future<void> _switchRole() async {
    try {
      await _prefsChannel.invokeMethod('savePref', {
        'key': 'app_role',
        'value': '',
      });
    } catch (_) {}
    if (!mounted) return;
    setState(() => _role = '');
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B1120),
        body: Center(
          child: CircularProgressIndicator(color: Color(0xFF38BDF8)),
        ),
      );
    }

    if (_role == 'tv' || _role == 'phone') {
      return Stack(
        children: [
          _role == 'tv'
              ? const TvClientHomePage()
              : const PhoneViewerHomePage(),
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.only(top: 8, right: 12),
                child: Material(
                  color: const Color(0xCC1E293B),
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _switchRole,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _role == 'tv' ? Icons.tv : Icons.phone_android,
                            size: 14,
                            color: const Color(0xFF38BDF8),
                          ),
                          const SizedBox(width: 6),
                          const Text(
                            'Switch Role',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFF8FAFC),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFF0B1120),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(
                    Icons.shield_rounded,
                    size: 56,
                    color: Color(0xFF38BDF8),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'KidsTVGuard',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFFF8FAFC),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Dual-Role App • Choose how this device will be used',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                  const SizedBox(height: 28),
                  _RoleCard(
                    icon: Icons.tv_rounded,
                    accent: const Color(0xFF22C55E),
                    title: 'Android TV Box (Client)',
                    subtitle:
                        'Run on the kids TV box to stream screen, audio & enforce timers/locks.',
                    onTap: () => _selectRole('tv'),
                  ),
                  const SizedBox(height: 16),
                  _RoleCard(
                    icon: Icons.phone_android_rounded,
                    accent: const Color(0xFF38BDF8),
                    title: 'Parent Phone (Viewer & Remote)',
                    subtitle:
                        'Monitor live TV, control timers, send break alerts & connect over Wi-Fi or Relay.',
                    onTap: () => _selectRole('phone'),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Checkbox(
                        value: _rememberChoice,
                        activeColor: const Color(0xFF38BDF8),
                        onChanged: (v) =>
                            setState(() => _rememberChoice = v ?? true),
                      ),
                      const Text(
                        'Remember my choice on startup',
                        style: TextStyle(
                          color: Color(0xFFCBD5E1),
                          fontSize: 13,
                        ),
                      ),
                    ],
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

class _RoleCard extends StatelessWidget {
  const _RoleCard({
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF1E293B),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: 0.45)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 32, color: accent),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFFF8FAFC),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Color(0xFF94A3B8),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.arrow_forward_ios_rounded, size: 16, color: accent),
            ],
          ),
        ),
      ),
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
  static const MethodChannel _castChannel =
      MethodChannel('com.kidstvguard.flutter.tv_client/cast');
  static const EventChannel _eventChannel =
      EventChannel('com.kidstvguard.flutter.tv_client/events');

  StreamSubscription<dynamic>? _eventSub;
  String _ipAddress = '0.0.0.0';
  String _roomCode = '';
  bool _relayConnected = false;
  bool _running = false;
  bool _casting = false;
  bool _audioActive = false;
  bool _remoteControlReady = false;
  bool _locked = false;
  int _timerRemainingSec = 0;
  int _timerTotalSec = 0;
  int _safetyScore = 100;
  String _eyeStrainRisk = 'LOW';
  String _parentMessage = 'Messages from parent phone will appear here.';
  String _statusText = 'Initializing TV Guard...';
  int _lastMessageTs = 0;
  bool _showCenteredMessage = false;
  Timer? _messageHideTimer;

  @override
  void initState() {
    super.initState();
    _loadLocalIp();
    _listenServiceEvents();
    _syncInitialServiceState();
  }

  Future<void> _loadLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            if (!mounted) return;
            setState(() => _ipAddress = addr.address);
            return;
          }
        }
      }
    } catch (_) {}
  }

  void _listenServiceEvents() {
    try {
      _eventSub = _eventChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (event is String && event.isNotEmpty) {
            _applyStatusJson(event);
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  Future<void> _syncInitialServiceState() async {
    try {
      final res = await _castChannel.invokeMapMethod<String, dynamic>('getStatus');
      final a11yOk = res?['accessibilityEnabled'] == true;
      if (!a11yOk && mounted) {
        await _promptAccessibilityIfNeeded();
      }
      if (res != null && res['running'] == true) {
        _applyStatusJson(res['json'] as String? ?? '{}');
        if (!_casting && mounted) {
          await _enableScreenCast();
        }
      } else if (res != null && res['running'] == false && mounted) {
        await _startGuard(requestCast: true);
      }
    } catch (_) {}
  }

  Future<void> _promptAccessibilityIfNeeded() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Enable Accessibility Permission'),
        content: const Text(
          'Enable KidsTVGuard in TV Accessibility Settings so screen casting can '
          'auto-start, auto-minimize on boot, and support remote Touch/Mouse control.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Later'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _castChannel.invokeMethod<bool>('openAccessibilitySettings');
            },
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF7C3AED)),
            child: const Text('Enable Accessibility'),
          ),
        ],
      ),
    );
  }

  void _applyStatusJson(String jsonStr) {
    try {
      final data = jsonDecode(jsonStr);
      if (data is! Map<String, dynamic> || data.isEmpty || !mounted) return;
      final msgTs = (data['messageTimestampMs'] as num?)?.toInt() ?? 0;
      setState(() {
        _running = (data['streaming'] as bool?) ?? _running;
        _casting = (data['casting'] as bool?) ?? _casting;
        _audioActive = (data['audioActive'] as bool?) ?? _audioActive;
        _remoteControlReady = (data['remoteControlReady'] as bool?) ?? _remoteControlReady;
        _locked = (data['locked'] as bool?) ?? false;
        _timerRemainingSec = (data['timerRemainingSec'] as num?)?.toInt() ?? 0;
        _timerTotalSec = (data['timerTotalSec'] as num?)?.toInt() ?? 0;
        _safetyScore = (data['safetyScore'] as num?)?.toInt() ?? 100;
        _eyeStrainRisk = (data['eyeStrainRisk'] as String?) ?? 'LOW';
        _parentMessage = (data['message'] as String?) ?? _parentMessage;
        _roomCode = (data['roomCode'] as String?) ?? _roomCode;
        _relayConnected = (data['relayConnected'] as bool?) ?? _relayConnected;
        final localIp = data['localIp'] as String?;
        if (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0') {
          _ipAddress = localIp;
        }
        if (msgTs > 0 && msgTs != _lastMessageTs) {
          _lastMessageTs = msgTs;
          _showCenteredMessage = true;
          _messageHideTimer?.cancel();
          _messageHideTimer = Timer(const Duration(seconds: 15), () {
            if (mounted) setState(() => _showCenteredMessage = false);
          });
        }
        final castErr = (data['castError'] as String?) ?? '';
        if (!_running) {
          _statusText = 'Stopped';
        } else if (_locked) {
          _statusText = 'LOCKED - Unlock from Parent Phone';
        } else if (castErr.isNotEmpty) {
          _statusText = 'Cast Error: $castErr';
        } else if (_casting) {
          _statusText = 'Casting Live (Screen + Audio) on port $_port';
        } else {
          _statusText = 'Ready - Tap Start Cast to share screen';
        }
      });
    } catch (_) {}
  }

  Future<void> _startGuard({bool requestCast = true}) async {
    try {
      final res = await _castChannel.invokeMapMethod<String, dynamic>(
        'startGuard',
        {'requestCast': requestCast},
      );
      if (!mounted) return;
      setState(() {
        _running = res?['started'] == true;
        _casting = res?['casting'] == true;
      });
    } catch (e) {
      if (mounted) setState(() => _statusText = 'Start failed: $e');
    }
  }

  Future<void> _enableScreenCast() async {
    try {
      final res = await _castChannel.invokeMapMethod<String, dynamic>('enableScreenCast');
      if (!mounted) return;
      setState(() => _casting = res?['casting'] == true);
    } catch (_) {}
  }

  Future<void> _stopGuard() async {
    try {
      await _castChannel.invokeMethod('stopGuard');
      if (!mounted) return;
      setState(() {
        _running = false;
        _casting = false;
        _audioActive = false;
        _locked = false;
        _timerRemainingSec = 0;
        _statusText = 'Stopped';
      });
    } catch (_) {}
  }

  String _formatDuration(int totalSeconds) {
    final mins = totalSeconds ~/ 60;
    final secs = totalSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}m ${secs.toString().padLeft(2, '0')}s';
  }

  @override
  void dispose() {
    _messageHideTimer?.cancel();
    _eventSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final timerLabel = _timerRemainingSec > 0
        ? '${_formatDuration(_timerRemainingSec)} remaining'
        : (_locked ? 'LOCKED' : 'No timer');
    final progress = (_timerTotalSec > 0 && _timerRemainingSec > 0)
        ? (_timerRemainingSec / _timerTotalSec).clamp(0.0, 1.0)
        : 0.0;

    return PopScope(
      canPop: !_locked,
      child: Scaffold(
        body: SafeArea(
          child: Stack(
            children: [
              SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.tv_rounded, color: Color(0xFF38BDF8), size: 30),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'KidsTVGuard TV Client',
                            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: (_casting ? const Color(0xFF22C55E) : const Color(0xFF64748B))
                                .withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: _casting ? const Color(0xFF22C55E) : const Color(0xFF64748B),
                            ),
                          ),
                          child: Text(
                            _casting ? 'CASTING LIVE' : 'IDLE',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _casting ? const Color(0xFF22C55E) : const Color(0xFF94A3B8),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _casting ? const Color(0xFF0284C7) : const Color(0xFF334155),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Wi-Fi: http://$_ipAddress:$_port',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF38BDF8),
                            ),
                          ),
                          if (_roomCode.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              'Any-Network Room Code: $_roomCode ${_relayConnected ? '(Online)' : '(Connecting...)'}',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _relayConnected
                                    ? const Color(0xFF4ADE80)
                                    : const Color(0xFFFBBF24),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(
                            _statusText,
                            style: TextStyle(
                              fontSize: 14,
                              color: _locked ? const Color(0xFFF87171) : const Color(0xFF22C55E),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Timer: $timerLabel  •  AI Safety: $_safetyScore/100 ($_eyeStrainRisk)',
                            style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 14),
                          ),
                          if (_timerRemainingSec > 0) ...[
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              value: progress,
                              minHeight: 6,
                              backgroundColor: const Color(0xFF0F172A),
                              valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFFBBF24)),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        ElevatedButton.icon(
                          onPressed: _running
                              ? (_casting ? null : _enableScreenCast)
                              : () => _startGuard(requestCast: true),
                          icon: const Icon(Icons.cast_connected),
                          label: const Text('Start TV Guard & Cast'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0284C7),
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                          ),
                        ),
                        if (_running)
                          ElevatedButton.icon(
                            onPressed: () => _castChannel.invokeMethod('minimizeToBackground'),
                            icon: const Icon(Icons.visibility_off),
                            label: const Text('Minimize'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0F766E),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            ),
                          ),
                        ElevatedButton.icon(
                          onPressed: _running ? _stopGuard : null,
                          icon: const Icon(Icons.stop_circle_outlined),
                          label: const Text('Stop TV Guard'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFDC2626),
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: () async {
                            final opened = await _castChannel.invokeMethod<bool>(
                              'openAccessibilitySettings',
                            );
                            if (opened == false && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Open TV Settings → Accessibility → KidsTVGuard',
                                  ),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.mouse),
                          label: Text(_remoteControlReady ? 'Touch/Mouse ON' : 'Enable Touch/Mouse'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _remoteControlReady
                                ? const Color(0xFF15803D)
                                : const Color(0xFF7C3AED),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: Text(
                        'Parent Message: $_parentMessage',
                        style: const TextStyle(color: Color(0xFFFDE68A), fontSize: 14),
                      ),
                    ),
                  ],
                ),
              ),
              if (_showCenteredMessage && !_locked)
                Positioned.fill(
                  child: Container(
                    color: const Color(0xAA000000),
                    padding: const EdgeInsets.all(32),
                    child: Center(
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 540),
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: const Color(0xFFFBBF24), width: 2),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.campaign, size: 48, color: Color(0xFFFBBF24)),
                            const SizedBox(height: 12),
                            Text(
                              _parentMessage,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 18),
                            ElevatedButton(
                              onPressed: () => setState(() => _showCenteredMessage = false),
                              child: const Text('OK'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (_locked)
                Positioned.fill(
                  child: AbsorbPointer(
                    absorbing: true,
                    child: Container(
                      color: const Color(0xFA450A0A),
                      padding: const EdgeInsets.all(32),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.lock_clock, size: 76, color: Color(0xFFFCA5A5)),
                            const SizedBox(height: 16),
                            const Text(
                              'TV LOCKED',
                              style: TextStyle(
                                fontSize: 34,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _parentMessage,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 18, color: Color(0xFFFDE68A)),
                            ),
                            const SizedBox(height: 16),
                            const Text(
                              'Only Parent Phone can unlock this TV.',
                              style: TextStyle(fontSize: 14, color: Color(0xFFFECACA)),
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
