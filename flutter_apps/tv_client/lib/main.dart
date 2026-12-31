import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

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
  static const MethodChannel _castChannel =
      MethodChannel('com.kidstvguard.flutter.tv_client/cast');
  static const EventChannel _eventChannel =
      EventChannel('com.kidstvguard.flutter.tv_client/events');

  StreamSubscription<dynamic>? _eventSub;
  String _ipAddress = '0.0.0.0';
  String _ipv6Address = '';
  String _publicIp = '';
  bool _upnpMapped = false;
  String _portForwardStatus = 'UPnP Port Forward: idle';
  String _roomCode = '';
  bool _relayConnected = false;
  String _relayStatus = 'Starting Cloud Relay...';
  bool _running = false;
  bool _casting = false;
  bool _audioActive = false;
  bool _remoteControlReady = false;
  bool _locked = false;
  int _timerRemainingSec = 0;
  int _timerTotalSec = 0;
  int _watchedSeconds = 0;
  int _safetyScore = 100;
  int _brightnessPct = 55;
  int _blueLightPct = 34;
  bool _bedtimeAlert = false;
  String _eyeStrainRisk = 'LOW';
  String _aiSummary = 'Watched 0m • Eye-strain: LOW';
  String _parentMessage = 'Messages from parent phone will appear here.';
  String _statusText = 'Idle - Ready to start TV Guard & Screen Cast';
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
      if (res != null && res['running'] == true) {
        final jsonStr = res['json'] as String? ?? '{}';
        _applyStatusJson(jsonStr);
        if (!_casting && mounted) {
          await _enableScreenCast();
        }
      } else if (res != null && res['running'] == false && mounted) {
        await _startGuard(requestCast: true);
      }
    } catch (_) {}
  }

  void _applyStatusJson(String jsonStr) {
    try {
      final data = jsonDecode(jsonStr);
      if (data is! Map<String, dynamic> || data.isEmpty) return;
      if (!mounted) return;
      final msgTs = (data['messageTimestampMs'] as num?)?.toInt() ?? 0;
      setState(() {
        _running = (data['streaming'] as bool?) ?? _running;
        _casting = (data['casting'] as bool?) ?? _casting;
        _audioActive = (data['audioActive'] as bool?) ?? _audioActive;
        _remoteControlReady = (data['remoteControlReady'] as bool?) ?? _remoteControlReady;
        _locked = (data['locked'] as bool?) ?? false;
        _timerRemainingSec = (data['timerRemainingSec'] as num?)?.toInt() ?? 0;
        _timerTotalSec = (data['timerTotalSec'] as num?)?.toInt() ?? 0;
        _watchedSeconds = (data['watchedSeconds'] as num?)?.toInt() ?? 0;
        _safetyScore = (data['safetyScore'] as num?)?.toInt() ?? 100;
        _brightnessPct = (data['brightnessPct'] as num?)?.toInt() ?? 55;
        _blueLightPct = (data['blueLightPct'] as num?)?.toInt() ?? 34;
        _bedtimeAlert = (data['bedtimeAlert'] as bool?) ?? false;
        _eyeStrainRisk = (data['eyeStrainRisk'] as String?) ?? 'LOW';
        _aiSummary = (data['summary'] as String?) ?? _aiSummary;
        _parentMessage = (data['message'] as String?) ?? _parentMessage;
        if (msgTs > 0 && msgTs != _lastMessageTs) {
          _lastMessageTs = msgTs;
          _showCenteredMessage = true;
          _messageHideTimer?.cancel();
          _messageHideTimer = Timer(const Duration(seconds: 15), () {
            if (mounted) setState(() => _showCenteredMessage = false);
          });
        }
        _ipv6Address = (data['ipv6Address'] as String?) ?? _ipv6Address;
        _publicIp = (data['publicIp'] as String?) ?? _publicIp;
        _upnpMapped = (data['upnpMapped'] as bool?) ?? _upnpMapped;
        _portForwardStatus = (data['portForwardStatus'] as String?) ?? _portForwardStatus;
        _roomCode = (data['roomCode'] as String?) ?? _roomCode;
        _relayConnected = (data['relayConnected'] as bool?) ?? _relayConnected;
        _relayStatus = (data['relayStatus'] as String?) ?? _relayStatus;
        final localIp = data['localIp'] as String?;
        if (localIp != null && localIp.isNotEmpty && localIp != '0.0.0.0') {
          _ipAddress = localIp;
        }
        if (!_running) {
          _statusText = 'Stopped - TV Guard idle';
        } else if (_locked) {
          _statusText = 'LOCKED - Waiting for parent unlock on phone';
        } else if (_casting) {
          _statusText = 'Live Screen & Audio Cast active on port $_port';
        } else {
          _statusText = 'TV Guard active (Screen Cast paused) on port $_port';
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
      final started = res?['started'] == true;
      final casting = res?['casting'] == true;
      setState(() {
        _running = started;
        _casting = casting;
        _statusText = casting
            ? 'Live Screen & Audio Cast active on port $_port'
            : 'TV Guard active (grant Screen Cast to mirror display)';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = 'Failed to start TV Guard: $e');
    }
  }

  Future<void> _enableScreenCast() async {
    try {
      final res = await _castChannel.invokeMapMethod<String, dynamic>('enableScreenCast');
      if (!mounted) return;
      final casting = res?['casting'] == true;
      setState(() {
        _casting = casting;
        _statusText = casting
            ? 'Live Screen & Audio Cast active on port $_port'
            : 'Screen Cast permission not granted';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = 'Screen Cast error: $e');
    }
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
        _statusText = 'Stopped - TV Guard idle';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = 'Error stopping: $e');
    }
  }

  Future<void> _sendLocalCommand(String action, {int minutes = 15, String text = ''}) async {
    try {
      await _castChannel.invokeMethod('sendLocalCommand', {
        'action': action,
        'minutes': minutes,
        'text': text,
      });
    } catch (_) {}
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
    _messageHideTimer?.cancel();
    _eventSub?.cancel();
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
                        const Icon(Icons.tv_rounded, color: Color(0xFF38BDF8), size: 32),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'KidsTVGuard TV Client',
                                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                'Live Screen + Audio Cast • Background Timer • Remote Control',
                                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        _StatusChip(
                          label: _casting ? 'CASTING LIVE' : (_running ? 'GUARD ON' : 'IDLE'),
                          color: _casting
                              ? const Color(0xFF22C55E)
                              : (_running ? const Color(0xFFF59E0B) : const Color(0xFF64748B)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: _casting ? const Color(0xFF0284C7) : const Color(0xFF334155),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'LAN: http://$_ipAddress:$_port',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF38BDF8),
                            ),
                          ),
                          if (_roomCode.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: const Color(0xFF0F172A),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: _relayConnected
                                      ? const Color(0xFF22C55E)
                                      : const Color(0xFFF59E0B),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.cloud_done,
                                    size: 18,
                                    color: _relayConnected
                                        ? const Color(0xFF22C55E)
                                        : const Color(0xFFF59E0B),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Any-Network Room Code: $_roomCode  •  $_relayStatus',
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFFFDE68A),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (_ipv6Address.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'IPv6 (Cross-Network): http://[$_ipv6Address]:$_port',
                              style: const TextStyle(fontSize: 12, color: Color(0xFF7DD3FC)),
                            ),
                          ],
                          const SizedBox(height: 6),
                          Text(
                            _publicIp.isNotEmpty
                                ? 'Remote (Port-Forward): http://$_publicIp:$_port${_upnpMapped ? ' (UPnP OK)' : ''}'
                                : _portForwardStatus,
                            style: TextStyle(
                              fontSize: 13,
                              color: _upnpMapped
                                  ? const Color(0xFF4ADE80)
                                  : const Color(0xFF94A3B8),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _statusText,
                            style: TextStyle(
                              fontSize: 15,
                              color: _locked ? const Color(0xFFF87171) : const Color(0xFF22C55E),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              const Icon(Icons.timer_outlined, color: Color(0xFFFBBF24), size: 18),
                              const SizedBox(width: 8),
                              Text(
                                'TV Timer: $timerLabel',
                                style: const TextStyle(
                                  color: Color(0xFFFBBF24),
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          if (_timerRemainingSec > 0) ...[
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: progress,
                                minHeight: 8,
                                backgroundColor: const Color(0xFF0F172A),
                                valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFFBBF24)),
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              _MetricPill(label: 'AI Score', value: '$_safetyScore/100'),
                              _MetricPill(label: 'Eye Strain', value: _eyeStrainRisk),
                              _MetricPill(
                                label: 'Audio',
                                value: _audioActive ? 'ON' : 'OFF',
                                highlight: _audioActive ? const Color(0xFF4ADE80) : null,
                              ),
                              _MetricPill(
                                label: 'Touch/Mouse',
                                value: _remoteControlReady ? 'READY' : 'OFF',
                                highlight: _remoteControlReady ? const Color(0xFF4ADE80) : null,
                              ),
                              _MetricPill(label: 'Brightness', value: '$_brightnessPct%'),
                              _MetricPill(label: 'Blue Light', value: '$_blueLightPct%'),
                              _MetricPill(label: 'Watched', value: '${_watchedSeconds ~/ 60}m'),
                              if (_bedtimeAlert)
                                const _MetricPill(
                                  label: 'Bedtime',
                                  value: 'ALERT',
                                  highlight: Color(0xFFF87171),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _aiSummary,
                            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        ElevatedButton.icon(
                          onPressed: _running ? null : () => _startGuard(requestCast: true),
                          icon: const Icon(Icons.cast_connected),
                          label: const Text('Start TV Guard & Cast'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF0284C7),
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                          ),
                        ),
                        if (_running && !_casting)
                          ElevatedButton.icon(
                            onPressed: _enableScreenCast,
                            icon: const Icon(Icons.screen_share),
                            label: const Text('Enable Screen Cast'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF16A34A),
                              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                            ),
                          ),
                        if (_running)
                          ElevatedButton.icon(
                            onPressed: () => _castChannel.invokeMethod('minimizeToBackground'),
                            icon: const Icon(Icons.visibility_off),
                            label: const Text('Run in Background'),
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
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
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
                                    'Open TV Settings → Accessibility → KidsTVGuard to enable Touch/Mouse',
                                  ),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.mouse),
                          label: Text(
                            _remoteControlReady ? 'Touch/Mouse Enabled' : 'Enable Touch/Mouse',
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _remoteControlReady
                                ? const Color(0xFF15803D)
                                : const Color(0xFF7C3AED),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: () =>
                              _castChannel.invokeMethod('requestBatteryUnrestricted'),
                          icon: const Icon(Icons.battery_saver),
                          label: const Text('Always-On Background'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF334155),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          ),
                        ),
                        if (_running)
                          ElevatedButton.icon(
                            onPressed: () => _castChannel.invokeMethod('refreshPortForward'),
                            icon: const Icon(Icons.public),
                            label: const Text('Refresh Port-Forward'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF0F766E),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            ),
                          ),
                      ],
                    ),
                    if (_running) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'Quick TV Timer (Local)',
                        style: TextStyle(fontSize: 14, color: Color(0xFF94A3B8)),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: () => _sendLocalCommand('timer', minutes: 15),
                            child: const Text('15m'),
                          ),
                          OutlinedButton(
                            onPressed: () => _sendLocalCommand('timer', minutes: 30),
                            child: const Text('30m'),
                          ),
                          OutlinedButton(
                            onPressed: () => _sendLocalCommand('timer', minutes: 45),
                            child: const Text('45m'),
                          ),
                          OutlinedButton(
                            onPressed: () => _sendLocalCommand('cancel_timer'),
                            child: const Text('Clear Timer'),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 18),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.message_outlined, color: Color(0xFFFDE68A)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Parent Message: $_parentMessage',
                              style: const TextStyle(color: Color(0xFFFDE68A), fontSize: 15),
                            ),
                          ),
                        ],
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
                        constraints: const BoxConstraints(maxWidth: 560),
                        padding: const EdgeInsets.all(28),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFFFBBF24), width: 2.5),
                          boxShadow: const [
                            BoxShadow(color: Colors.black54, blurRadius: 24),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.campaign, size: 52, color: Color(0xFFFBBF24)),
                            const SizedBox(height: 12),
                            const Text(
                              'MESSAGE FROM PARENT',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1.5,
                                color: Color(0xFF38BDF8),
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              _parentMessage,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 20),
                            ElevatedButton(
                              onPressed: () => setState(() => _showCenteredMessage = false),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0284C7),
                                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                              ),
                              child: const Text('OK, Got It'),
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
                            const Icon(Icons.lock_clock, size: 80, color: Color(0xFFFCA5A5)),
                            const SizedBox(height: 18),
                            const Text(
                              'TV LOCKED',
                              style: TextStyle(
                                fontSize: 36,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _parentMessage,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 20, color: Color(0xFFFDE68A)),
                            ),
                            const SizedBox(height: 20),
                            const Text(
                              'TV remote controls are disabled.\nOnly the Parent Phone app can unlock this TV.',
                              textAlign: TextAlign.center,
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

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12),
      ),
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({
    required this.label,
    required this.value,
    this.highlight,
  });

  final String label;
  final String value;
  final Color? highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: highlight ?? const Color(0xFFE2E8F0),
        ),
      ),
    );
  }
}
