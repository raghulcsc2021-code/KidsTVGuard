import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

void main() {
  runApp(const KidsTvGuardTvApp());
}

class KidsTvGuardTvApp extends StatefulWidget {
  const KidsTvGuardTvApp({super.key});

  @override
  State<KidsTvGuardTvApp> createState() => _KidsTvGuardTvAppState();
}

class _KidsTvGuardTvAppState extends State<KidsTvGuardTvApp> {
  static const MethodChannel _castChannel =
      MethodChannel('com.kidstvguard.flutter.tv_client/cast');
  bool _isDark = true;

  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    try {
      final saved = await _castChannel.invokeMethod<String>('getPref', {'key': 'theme_mode'});
      if (mounted && saved == 'light') {
        setState(() => _isDark = false);
      }
    } catch (_) {}
  }

  Future<void> _toggleTheme() async {
    final next = !_isDark;
    setState(() => _isDark = next);
    try {
      await _castChannel.invokeMethod('savePref', {
        'key': 'theme_mode',
        'value': next ? 'dark' : 'light',
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KidsTVGuard TV',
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
      home: TvClientHomePage(isDark: _isDark, onToggleTheme: _toggleTheme),
    );
  }
}

class TvClientHomePage extends StatefulWidget {
  const TvClientHomePage({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
  });

  final bool isDark;
  final VoidCallback onToggleTheme;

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
  String _portForwardStatus = 'UPnP Port Forward: checking...';
  String _roomCode = '';
  bool _relayConnected = false;
  String _relayStatus = 'Connecting Cloud Relay...';
  bool _running = false;
  bool _casting = false;
  bool _audioActive = false;
  bool _remoteControlReady = false;
  bool _overlayGranted = false;
  bool _rememberOverlay = true;
  bool _nightFilter = false;
  bool _autoEyeCare = true;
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
  String _aiRiskForecast = 'Healthy viewing pace';
  String _aiRecommendation = 'Safe to continue watching';
  String _parentMessage = 'Messages from parent phone will appear here.';
  String _statusText = 'Initializing TV Guard & Auto-Cast...';
  int _lastMessageTs = 0;
  bool _showCenteredMessage = false;
  Timer? _messageHideTimer;

  @override
  void initState() {
    super.initState();
    _loadLocalIp();
    _loadOverlayState();
    _listenServiceEvents();
    _syncInitialServiceState();
  }

  Future<void> _loadOverlayState() async {
    try {
      final rem = await _castChannel.invokeMethod<String>('getPref', {'key': 'remember_overlay'});
      final granted = await _castChannel.invokeMethod<bool>('canDrawOverlays') ?? false;
      if (!mounted) return;
      setState(() {
        _rememberOverlay = rem != '0';
        _overlayGranted = granted;
      });
      if (_rememberOverlay && !granted) {
        await _castChannel.invokeMethod('openOverlaySettings');
      }
    } catch (_) {}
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
        _nightFilter = (data['nightFilter'] as bool?) ?? _nightFilter;
        _autoEyeCare = (data['autoEyeCare'] as bool?) ?? _autoEyeCare;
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
        _aiRiskForecast = (data['aiRiskForecast'] as String?) ?? _aiRiskForecast;
        _aiRecommendation = (data['aiRecommendation'] as String?) ?? _aiRecommendation;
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
        final castErr = (data['castError'] as String?) ?? '';
        if (!_running) {
          _statusText = 'Stopped - TV Guard idle';
        } else if (_locked) {
          _statusText = 'LOCKED - Waiting for parent unlock on phone';
        } else if (castErr.isNotEmpty) {
          _statusText = 'Cast Error: $castErr';
        } else if (_casting) {
          _statusText = 'Live Screen & Audio Cast active on port $_port';
        } else {
          _statusText = 'Background Guard active on port $_port';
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
            : 'Background Guard active (enable Touch/Mouse for hands-free auto-cast)';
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
            : 'Screen Cast waiting for permission';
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
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0EA5E9).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: const Color(0xFF38BDF8), width: 1.5),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFF38BDF8).withValues(alpha: 0.3),
                                  blurRadius: 16,
                                ),
                              ],
                            ),
                            child: const Icon(Icons.tv_rounded, color: Color(0xFF38BDF8), size: 30),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'KidsTVGuard TV Client',
                                  style: TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 0.3,
                                    color: widget.isDark ? Colors.white : const Color(0xFF0F172A),
                                  ),
                                ),
                                Text(
                                  'Always-On Background Guard • Zero-Delay Cast & Audio • AI Eye-Care',
                                  style: TextStyle(
                                    color: widget.isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _GlowingOnlineLed(online: _running),
                          const SizedBox(width: 10),
                          _StatusChip(
                            label: _casting ? 'CASTING LIVE' : (_running ? 'GUARD ON' : 'OFFLINE'),
                            color: _casting
                                ? const Color(0xFF22C55E)
                                : (_running ? const Color(0xFF22C55E) : const Color(0xFFEF4444)),
                          ),
                          const SizedBox(width: 8),
                          _TvGlowButton(
                            icon: widget.isDark ? Icons.light_mode : Icons.dark_mode,
                            label: widget.isDark ? 'Light' : 'Dark',
                            glowColor: widget.isDark ? const Color(0xFFFBBF24) : const Color(0xFF6366F1),
                            onPressed: widget.onToggleTheme,
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),

                      // Main Glass Dashboard Card
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: (widget.isDark ? const Color(0xFF111A2E) : Colors.white)
                              .withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: _casting
                                ? const Color(0xFF38BDF8).withValues(alpha: 0.65)
                                : (widget.isDark ? const Color(0xFF1E293B) : const Color(0xFFCBD5E1)),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: (_casting ? const Color(0xFF38BDF8) : Colors.black)
                                  .withValues(alpha: _casting ? 0.16 : 0.35),
                              blurRadius: 24,
                            ),
                          ],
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
                                        'LAN: http://$_ipAddress:$_port',
                                        style: const TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF38BDF8),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        _statusText,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          color: _locked
                                              ? const Color(0xFFF87171)
                                              : const Color(0xFF4ADE80),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                _SafetyGauge(score: _safetyScore),
                              ],
                            ),
                            if (_roomCode.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF091020),
                                  borderRadius: BorderRadius.circular(12),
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
                                    const SizedBox(width: 10),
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
                              const SizedBox(height: 6),
                              Text(
                                'IPv6: http://[$_ipv6Address]:$_port',
                                style: const TextStyle(fontSize: 12, color: Color(0xFF7DD3FC)),
                              ),
                            ],
                            const SizedBox(height: 4),
                            Text(
                              _publicIp.isNotEmpty
                                  ? 'Remote: http://$_publicIp:$_port${_upnpMapped ? ' (UPnP OK)' : ''}'
                                  : _portForwardStatus,
                              style: TextStyle(
                                fontSize: 12,
                                color: _upnpMapped
                                    ? const Color(0xFF4ADE80)
                                    : const Color(0xFF94A3B8),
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
                                    fontSize: 15,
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
                            const SizedBox(height: 14),
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              children: [
                                _MetricPill(label: 'Eye Strain', value: _eyeStrainRisk),
                                _MetricPill(
                                  label: 'TV Audio',
                                  value: _audioActive ? 'LIVE' : 'OFF',
                                  highlight: _audioActive ? const Color(0xFF4ADE80) : null,
                                ),
                                _MetricPill(
                                  label: 'Touch/Mouse',
                                  value: _remoteControlReady ? 'READY' : 'ENABLE',
                                  highlight: _remoteControlReady
                                      ? const Color(0xFF4ADE80)
                                      : const Color(0xFFFBBF24),
                                ),
                                _MetricPill(
                                  label: 'Night Filter',
                                  value: _nightFilter ? 'ON' : 'OFF',
                                  highlight: _nightFilter ? const Color(0xFFF59E0B) : null,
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
                              style: TextStyle(
                                color: widget.isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: widget.isDark ? const Color(0xFF091020) : const Color(0xFFF0F9FF),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFF6366F1).withValues(alpha: 0.45),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.auto_awesome, color: Color(0xFF818CF8), size: 18),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'AI Forecast: $_aiRiskForecast',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                            color: widget.isDark ? const Color(0xFFC7D2FE) : const Color(0xFF3730A3),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Recommendation: $_aiRecommendation',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: widget.isDark ? const Color(0xFF94A3B8) : const Color(0xFF334155),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),

                      // Glowing Focus Action Buttons
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          _TvGlowButton(
                            autofocus: true,
                            icon: Icons.cast_connected,
                            label: _running ? 'Guard Running' : 'Start TV Guard & Cast',
                            glowColor: const Color(0xFF38BDF8),
                            isActive: _running,
                            onPressed: _running ? null : () => _startGuard(requestCast: true),
                          ),
                          if (_running && !_casting)
                            _TvGlowButton(
                              icon: Icons.screen_share,
                              label: 'Enable Screen Cast',
                              glowColor: const Color(0xFF22C55E),
                              isActive: true,
                              onPressed: _enableScreenCast,
                            ),
                          if (_running)
                            _TvGlowButton(
                              icon: Icons.visibility_off,
                              label: 'Run in Background',
                              glowColor: const Color(0xFF14B8A6),
                              onPressed: () => _castChannel.invokeMethod('minimizeToBackground'),
                            ),
                          _TvGlowButton(
                            icon: Icons.layers,
                            label: _overlayGranted
                                ? 'Draw Over Apps: OK'
                                : 'Allow Draw Over Apps',
                            glowColor: _overlayGranted
                                ? const Color(0xFF22C55E)
                                : const Color(0xFFF59E0B),
                            isActive: _overlayGranted,
                            onPressed: () async {
                              await _castChannel.invokeMethod('openOverlaySettings');
                              await Future<void>.delayed(const Duration(milliseconds: 800));
                              final g = await _castChannel.invokeMethod<bool>('canDrawOverlays') ?? false;
                              if (mounted) setState(() => _overlayGranted = g);
                            },
                          ),
                          _TvGlowButton(
                            icon: _rememberOverlay ? Icons.check_box : Icons.check_box_outline_blank,
                            label: 'Remember Overlay',
                            glowColor: _rememberOverlay ? const Color(0xFF38BDF8) : const Color(0xFF64748B),
                            isActive: _rememberOverlay,
                            onPressed: () async {
                              final next = !_rememberOverlay;
                              setState(() => _rememberOverlay = next);
                              await _castChannel.invokeMethod('savePref', {
                                'key': 'remember_overlay',
                                'value': next ? '1' : '0',
                              });
                            },
                          ),
                          _TvGlowButton(
                            icon: Icons.nightlight_round,
                            label: _autoEyeCare ? 'AI Auto Eye-Care: ON' : 'AI Auto Eye-Care: OFF',
                            glowColor: _autoEyeCare ? const Color(0xFF818CF8) : const Color(0xFF64748B),
                            isActive: _autoEyeCare,
                            onPressed: () {
                              final next = !_autoEyeCare;
                              setState(() => _autoEyeCare = next);
                              _sendLocalCommand('auto_eye_care', text: next ? '1' : '0');
                              _castChannel.invokeMethod('sendLocalCommand', {
                                'action': 'night_filter',
                                'text': next ? '1' : '0',
                              });
                            },
                          ),
                          _TvGlowButton(
                            icon: Icons.mouse,
                            label: _remoteControlReady
                                ? 'Touch/Mouse Ready'
                                : 'Enable Touch/Mouse & Auto-Cast',
                            glowColor: _remoteControlReady
                                ? const Color(0xFF22C55E)
                                : const Color(0xFFA855F7),
                            isActive: _remoteControlReady,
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
                          ),
                          _TvGlowButton(
                            icon: Icons.battery_saver,
                            label: 'Always-On Background',
                            glowColor: const Color(0xFF60A5FA),
                            onPressed: () =>
                                _castChannel.invokeMethod('requestBatteryUnrestricted'),
                          ),
                          if (_running)
                            _TvGlowButton(
                              icon: Icons.public,
                              label: 'Refresh Port-Forward',
                              glowColor: const Color(0xFF2DD4BF),
                              onPressed: () => _castChannel.invokeMethod('refreshPortForward'),
                            ),
                          _TvGlowButton(
                            icon: Icons.stop_circle_outlined,
                            label: 'Stop TV Guard',
                            glowColor: const Color(0xFFEF4444),
                            onPressed: _running ? _stopGuard : null,
                          ),
                        ],
                      ),

                      if (_running) ...[
                        const SizedBox(height: 18),
                        const Text(
                          'Quick TV Timer (Local)',
                          style: TextStyle(fontSize: 14, color: Color(0xFF94A3B8)),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            _TvGlowButton(
                              icon: Icons.timer,
                              label: '15m',
                              glowColor: const Color(0xFFF59E0B),
                              onPressed: () => _sendLocalCommand('timer', minutes: 15),
                            ),
                            _TvGlowButton(
                              icon: Icons.timer,
                              label: '30m',
                              glowColor: const Color(0xFFF59E0B),
                              onPressed: () => _sendLocalCommand('timer', minutes: 30),
                            ),
                            _TvGlowButton(
                              icon: Icons.timer,
                              label: '45m',
                              glowColor: const Color(0xFFF59E0B),
                              onPressed: () => _sendLocalCommand('timer', minutes: 45),
                            ),
                            _TvGlowButton(
                              icon: Icons.clear,
                              label: 'Clear Timer',
                              glowColor: const Color(0xFF94A3B8),
                              onPressed: () => _sendLocalCommand('cancel_timer'),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 18),

                      // Parent Message Banner
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: const Color(0xFF111A2E),
                          borderRadius: BorderRadius.circular(14),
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

                // Centered Parent Message Overlay
                if (_showCenteredMessage && !_locked)
                  Positioned.fill(
                    child: Container(
                      color: const Color(0xBB000000),
                      padding: const EdgeInsets.all(32),
                      child: Center(
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 560),
                          padding: const EdgeInsets.all(28),
                          decoration: BoxDecoration(
                            color: const Color(0xFF111A2E),
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(color: const Color(0xFFFBBF24), width: 2.5),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFFFBBF24).withValues(alpha: 0.35),
                                blurRadius: 32,
                              ),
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
                              _TvGlowButton(
                                icon: Icons.check_circle_outline,
                                label: 'OK, Got It',
                                glowColor: const Color(0xFF38BDF8),
                                isActive: true,
                                onPressed: () => setState(() => _showCenteredMessage = false),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Lock Screen Overlay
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
                              const Icon(Icons.lock_clock, size: 84, color: Color(0xFFFCA5A5)),
                              const SizedBox(height: 18),
                              const Text(
                                'TV LOCKED',
                                style: TextStyle(
                                  fontSize: 38,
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
      ),
    );
  }
}

class _TvGlowButton extends StatefulWidget {
  const _TvGlowButton({
    required this.icon,
    required this.label,
    required this.glowColor,
    required this.onPressed,
    this.isActive = false,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final Color glowColor;
  final VoidCallback? onPressed;
  final bool isActive;
  final bool autofocus;

  @override
  State<_TvGlowButton> createState() => _TvGlowButtonState();
}

class _TvGlowButtonState extends State<_TvGlowButton>
    with SingleTickerProviderStateMixin {
  bool _focused = false;
  bool _hovered = false;
  late final AnimationController _bubbleCtrl;

  @override
  void initState() {
    super.initState();
    _bubbleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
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
    final highlighted = !disabled && (_focused || _hovered || widget.isActive);
    final borderColor = disabled
        ? (isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1))
        : (highlighted ? widget.glowColor : widget.glowColor.withValues(alpha: 0.45));
    final fgColor = disabled
        ? const Color(0xFF64748B)
        : (isDark ? Colors.white : const Color(0xFF0F172A));

    return Focus(
      autofocus: widget.autofocus,
      onFocusChange: (f) => setState(() => _focused = f),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedScale(
          scale: _focused ? 1.04 : 1.0,
          duration: const Duration(milliseconds: 140),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: disabled
                  ? (isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0)).withValues(alpha: 0.5)
                  : (highlighted
                      ? widget.glowColor.withValues(alpha: isDark ? 0.24 : 0.16)
                      : (isDark ? const Color(0xFF162038) : Colors.white)),
              border: Border.all(
                color: borderColor,
                width: _focused ? 2.8 : (highlighted ? 2.0 : 1.2),
              ),
              boxShadow: highlighted
                  ? [
                      BoxShadow(
                        color: widget.glowColor.withValues(alpha: _focused ? 0.65 : 0.35),
                        blurRadius: _focused ? 20 : 12,
                        spreadRadius: _focused ? 2 : 0,
                      ),
                    ]
                  : const [],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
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
                                width: 64,
                                height: 64,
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
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(widget.icon, size: 20, color: fgColor),
                          const SizedBox(width: 8),
                          Text(
                            widget.label,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: fgColor,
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
        ),
      ),
    );
  }
}

class _GlowingOnlineLed extends StatelessWidget {
  const _GlowingOnlineLed({required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) {
    final color = online ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: Colors.white.withValues(alpha: 0.7), width: 1.5),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.85),
            blurRadius: 12,
            spreadRadius: 3,
          ),
        ],
      ),
    );
  }
}

class _SafetyGauge extends StatelessWidget {
  const _SafetyGauge({required this.score});
  final int score;

  @override
  Widget build(BuildContext context) {
    final color = score >= 75
        ? const Color(0xFF22C55E)
        : (score >= 50 ? const Color(0xFFF59E0B) : const Color(0xFFEF4444));
    return SizedBox(
      width: 68,
      height: 68,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(
            value: (score / 100).clamp(0.0, 1.0),
            strokeWidth: 6,
            backgroundColor: const Color(0xFF1E293B),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$score',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: color),
              ),
              const Text('AI', style: TextStyle(fontSize: 10, color: Color(0xFF94A3B8))),
            ],
          ),
        ],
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color, width: 1.5),
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: 0.35), blurRadius: 12),
        ],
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
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF091020),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlight?.withValues(alpha: 0.6) ?? const Color(0xFF1E293B),
        ),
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
