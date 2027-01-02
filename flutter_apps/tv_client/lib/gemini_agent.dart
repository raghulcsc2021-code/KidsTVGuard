import 'dart:convert';
import 'dart:io';

/// Gemini Helium AI Agent for KidsTVGuard.
/// Supports user-provided API key with in-memory or remembered preference.
class GeminiHeliumAgent {
  static const String displayName = 'Gemini Helium AI Agent';
  static const String primaryModel = 'gemini-helium';
  static const String fallbackModel = 'gemini-2.5-flash';

  String apiKey = '';
  bool rememberKey = true;

  Future<String> ask(String prompt, {String context = ''}) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      return _localAdvice(prompt, context);
    }

    final fullPrompt = [
      'You are the Gemini Helium AI assistant inside KidsTVGuard (dual-role Android TV / Phone parental control & streaming app).',
      'Give short, practical steps to help with streaming video/audio, Lock/Unlock TV, Room Code cross-network, or Home Wi-Fi.',
      if (context.isNotEmpty) 'Context: $context',
      'User: $prompt',
    ].join('\n\n');

    final first = await _callModel(primaryModel, key, fullPrompt);
    if (first != null) return first;

    final second = await _callModel(fallbackModel, key, fullPrompt);
    if (second != null) return second;

    return _localAdvice(prompt, context);
  }

  Future<String?> _callModel(String model, String key, String text) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$key',
      );
      final req = await client.postUrl(uri);
      req.headers.set('Content-Type', 'application/json');
      req.add(utf8.encode(jsonEncode({
        'contents': [
          {
            'parts': [
              {'text': text},
            ],
          },
        ],
      })));
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final json = jsonDecode(body) as Map<String, dynamic>;
      final candidates = json['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) return null;
      final content = (candidates.first as Map<String, dynamic>)['content'] as Map<String, dynamic>?;
      final parts = content?['parts'] as List<dynamic>?;
      if (parts == null || parts.isEmpty) return null;
      return ((parts.first as Map<String, dynamic>)['text'] as String?)?.trim();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  String _localAdvice(String prompt, String context) {
    return [
      'Gemini Helium Quick Guide (add an API key for live AI responses):',
      '1. Audio + Video: make sure Audio is ON (speaker icon) on the viewer and media volume is up on the kid device.',
      '2. Lock / Unlock TV: enable Accessibility permission for KidsTVGuard on the client TV/phone.',
      '3. Same Wi-Fi or Cross-Network: verify both devices share the same Room Code.',
      if (context.isNotEmpty) 'Status: $context',
    ].join('\n');
  }
}
