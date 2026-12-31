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
        scaffoldBackgroundColor: const Color(0xFF050816),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF38BDF8),
          secondary: Color(0xFF22C55E),
        ),
      ),
      home: const TvClientHomePage(),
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
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
  });

  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;
  final Color glowColor;
  final Color backgroundColor;
  final EdgeInsetsGeometry padding;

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
    final scale = _pressed ? 0.94 : (_focused ? 1.05 : 1.0);
    final baseColor = enabled ? widget.backgroundColor : const Color(0xFF334155);

    return AnimatedScale(
      scale: scale,
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutBack,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              baseColor.withValues(alpha: enabled ? 0.95 : 0.45),
              Color.lerp(baseColor, Colors.black, 0.25)!.withValues(alpha: enabled ? 0.95 : 0.45),
            ],
          ),
          border: Border.all(
            color: activeGlow
                ? widget.glowColor
                : Colors.white.withValues(alpha: enabled ? 0.18 : 0.06),
            width: _focused ? 2.2 : 1.2,
          ),
          boxShadow: [
            if (activeGlow)
              BoxShadow(
                color: widget.glowColor.withValues(alpha: _pressed ? 0.72 : 0.52),
                blurRadius: _pressed ? 24 : 18,
                spreadRadius: _pressed ? 2.5 : 1.2,
              ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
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
            borderRadius: BorderRadius.circular(16),
            splashColor: widget.glowColor.withValues(alpha: 0.42),
            highlightColor: Colors.white.withValues(alpha: 0.16),
            child: Padding(
              padding: widget.padding,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null) ...[
                    Icon(
                      widget.icon,
                      size: 19,
                      color: enabled ? Colors.white : const Color(0xFF94A3B8),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: enabled ? Colors.white : const Color(0xFF94A3B8),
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
  bool _hasAudioPermission = true;
  String _audioError = '';
  bool _remoteControlReady = false;
  bool _persistentCast = true;
  bool _nightFilter = false;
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
      if (res != null && mounted) {
        _hasAudioPermission = (res['hasAudioPermission'] as bool?) ?? true;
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

  void _applyStatusJson(String jsonStr) {
    try {
      final data = jsonDecode(jsonStr);
      if (data is! Map<String, dynamic> || data.isEmpty || !mounted) return;
      final msgTs = (data['messageTimestampMs'] as num?)?.toInt() ?? 0;
      setState(() {
        _running = (data['streaming'] as bool?) ?? _running;
        _casting = (data['casting'] as bool?) ?? _casting;
        _audioActive = (data['audioActive'] as bool?) ?? _audioActive;
        _audioError = (data['audioError'] as String?) ?? '';
        if (_audioActive) _hasAudioPermission = true;
        _remoteControlReady = (data['remoteControlReady'] as bool?) ?? _remoteControlReady;
        _persistentCast = (data['persistentCast'] as bool?) ?? _persistentCast;
        _nightFilter = (data['nightFilter'] as bool?) ?? _nightFilter;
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
          _statusText = _audioActive
              ? 'Casting Live (Screen + Audio) on port $_port'
              : 'Casting Live (Video) • ${_audioError.isNotEmpty ? _audioError : 'Audio standby'}';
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

  Future<void> _enableAudio() async {
    try {
      final ok = await _castChannel.invokeMethod<bool>('requestAudioPermission');
      if (ok == true && mounted) {
        setState(() => _hasAudioPermission = true);
      }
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

  Widget _statusPill(String label, bool active, Color activeColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: (active ? activeColor : const Color(0xFF334155)).withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: active ? activeColor : const Color(0xFF475569),
        ),
        boxShadow: [
          if (active)
            BoxShadow(
              color: activeColor.withValues(alpha: 0.35),
              blurRadius: 10,
            ),
        ],
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: active ? activeColor : const Color(0xFF94A3B8),
        ),
      ),
    );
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
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF050816), Color(0xFF0F172A), Color(0xFF0B132B)],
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
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFF38BDF8).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0xFF38BDF8).withValues(alpha: 0.5),
                              ),
                            ),
                            child: const Icon(Icons.tv_rounded, color: Color(0xFF38BDF8), size: 28),
                          ),
                          const SizedBox(width: 12),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'KidsTVGuard TV Pro',
                                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Real-Time Cast, Audio & Parent Protection',
                                  style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                                ),
                              ],
                            ),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              _statusPill(_casting ? 'CASTING LIVE' : 'IDLE', _casting, const Color(0xFF22C55E)),
                              _statusPill(_audioActive ? 'AUDIO ON' : 'AUDIO OFF', _audioActive, const Color(0xFF38BDF8)),
                              if (_nightFilter)
                                _statusPill('NIGHT FILTER', true, const Color(0xFFF59E0B)),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: const Color(0xFF111C33).withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: _casting ? const Color(0xFF38BDF8) : const Color(0xFF334155),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: (_casting ? const Color(0xFF0284C7) : Colors.black)
                                  .withValues(alpha: 0.25),
                              blurRadius: 18,
                            ),
                          ],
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
                              'Timer: $timerLabel  •  AI Safety: $_safetyScore/100 ($_eyeStrainRisk)  •  Keep-Alive: ${_persistentCast ? 'ON' : 'OFF'}',
                              style: const TextStyle(color: Color(0xFFFBBF24), fontSize: 13),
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
                          GlowBubbleButton(
                            onPressed: _running
                                ? (_casting ? null : _enableScreenCast)
                                : () => _startGuard(requestCast: true),
                            icon: Icons.cast_connected,
                            label: _casting ? 'Casting Active' : 'Start TV Guard & Cast',
                            backgroundColor: const Color(0xFF0284C7),
                            glowColor: const Color(0xFF38BDF8),
                          ),
                          if (!_audioActive || !_hasAudioPermission)
                            GlowBubbleButton(
                              onPressed: _enableAudio,
                              icon: Icons.volume_up_rounded,
                              label: 'Enable TV Audio',
                              backgroundColor: const Color(0xFF0891B2),
                              glowColor: const Color(0xFF22D3EE),
                            ),
                          if (_running)
                            GlowBubbleButton(
                              onPressed: () => _castChannel.invokeMethod('minimizeToBackground'),
                              icon: Icons.visibility_off,
                              label: 'Minimize',
                              backgroundColor: const Color(0xFF0F766E),
                              glowColor: const Color(0xFF2DD4BF),
                            ),
                          GlowBubbleButton(
                            onPressed: _running ? _stopGuard : null,
                            icon: Icons.stop_circle_outlined,
                            label: 'Stop TV Guard',
                            backgroundColor: const Color(0xFFDC2626),
                            glowColor: const Color(0xFFF87171),
                          ),
                          GlowBubbleButton(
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
                            icon: Icons.mouse,
                            label: _remoteControlReady ? 'Touch/Mouse ON' : 'Enable Touch/Mouse',
                            backgroundColor: _remoteControlReady
                                ? const Color(0xFF15803D)
                                : const Color(0xFF7C3AED),
                            glowColor: _remoteControlReady
                                ? const Color(0xFF4ADE80)
                                : const Color(0xFFA78BFA),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(12),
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
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFFFBBF24).withValues(alpha: 0.35),
                                blurRadius: 24,
                              ),
                            ],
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
                              GlowBubbleButton(
                                onPressed: () => setState(() => _showCenteredMessage = false),
                                label: 'OK',
                                icon: Icons.check_circle_outline,
                                backgroundColor: const Color(0xFFD97706),
                                glowColor: const Color(0xFFFBBF24),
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
                              const Icon(Icons.lock, size: 80, color: Color(0xFFF87171)),
                              const SizedBox(height: 16),
                              const Text(
                                'TV LOCKED BY PARENT',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                _parentMessage,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 18, color: Color(0xFFFECACA)),
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                'TV remote is disabled. Unlock only from the Parent Phone app.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 14, color: Color(0xFFFCA5A5)),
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
