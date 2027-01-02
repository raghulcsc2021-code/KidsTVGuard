import 'package:material_ui/material_ui.dart';

class PremiumFeatureItem {
  PremiumFeatureItem(this.id, this.category, this.title, this.subtitle, {this.enabled = true});
  final int id;
  final String category;
  final String title;
  final String subtitle;
  bool enabled;
}

class PremiumFeaturesPage extends StatefulWidget {
  const PremiumFeaturesPage({super.key});

  @override
  State<PremiumFeaturesPage> createState() => _PremiumFeaturesPageState();
}

class _PremiumFeaturesPageState extends State<PremiumFeaturesPage> {
  String _query = '';
  String _selectedCategory = 'All';

  late final List<PremiumFeatureItem> _features = [
    // Streaming & Audio (1-10)
    PremiumFeatureItem(1, 'Streaming', 'Live Video + Audio Sync', 'Stream kids screen and audio together with low latency'),
    PremiumFeatureItem(2, 'Streaming', 'Adaptive Quality (Auto/360p/480p/720p)', 'Switch stream quality smoothly like YouTube'),
    PremiumFeatureItem(3, 'Streaming', 'One-Tap Audio Mute / Unmute', 'Instantly mute or listen to the TV/phone audio'),
    PremiumFeatureItem(4, 'Streaming', 'Fullscreen Landscape Mode', 'Expand live stream edge-to-edge'),
    PremiumFeatureItem(5, 'Streaming', 'FPS Live Counter', 'Real-time frame rate indicator in viewer header'),
    PremiumFeatureItem(6, 'Streaming', 'Auto-Reconnect Stream', 'Automatically restores stream after brief drops'),
    PremiumFeatureItem(7, 'Streaming', 'Low-Data Saver Mode', 'Optimizes frame rate when on mobile data'),
    PremiumFeatureItem(8, 'Streaming', 'Instant Stream Refresh', 'Force-refresh live video & audio feed'),
    PremiumFeatureItem(9, 'Streaming', 'Picture Snapshot Capture', 'Save quick moment previews locally'),
    PremiumFeatureItem(10, 'Streaming', 'Audio Gain Boost', 'Amplifies quiet TV media audio for parent phone'),

    // Safety & Lock (11-20)
    PremiumFeatureItem(11, 'Safety', 'Instant Lock TV / Device', 'One-tap lock from parent phone'),
    PremiumFeatureItem(12, 'Safety', 'Instant Unlock TV / Device', 'Remote unlock without needing the TV remote'),
    PremiumFeatureItem(13, 'Safety', 'Parent PIN Protection', 'Guard critical settings with a parent PIN'),
    PremiumFeatureItem(14, 'Safety', 'Bedtime Auto-Lock', 'Automatically locks screen during bedtime hours'),
    PremiumFeatureItem(15, 'Safety', 'Break Alert Messages', 'Display friendly break reminders on kids screen'),
    PremiumFeatureItem(16, 'Safety', 'Eye-Strain Risk Monitor', 'Flags bright/long continuous viewing sessions'),
    PremiumFeatureItem(17, 'Safety', 'Rapid Scene-Change Alert', 'Detects over-stimulating rapid video cuts'),
    PremiumFeatureItem(18, 'Safety', 'App Approval Queue', 'Hold newly installed apps for parent OK'),
    PremiumFeatureItem(19, 'Safety', 'Settings Lock on Kids Mode', 'Blocks kids from changing system settings'),
    PremiumFeatureItem(20, 'Safety', 'Safe Search Enforcement', 'Keeps search results family-friendly'),

    // Screen Time (21-28)
    PremiumFeatureItem(21, 'Time', '15m Quick Timer', 'One-tap 15-minute viewing countdown'),
    PremiumFeatureItem(22, 'Time', '30m Quick Timer', 'One-tap 30-minute viewing countdown'),
    PremiumFeatureItem(23, 'Time', 'Custom Daily Watch Quota', 'Set personalized daily minute allowances'),
    PremiumFeatureItem(24, 'Time', 'Weekend Bonus Allowance', 'Allow extra minutes on Saturdays & Sundays'),
    PremiumFeatureItem(25, 'Time', 'Corner Time-Left Overlay', 'Show subtle remaining minutes over apps'),
    PremiumFeatureItem(26, 'Time', 'Pause Whole TV', 'Freeze watching immediately for dinner or study'),
    PremiumFeatureItem(27, 'Time', 'Sleep Timer Auto-Off', 'Schedule automatic shutdown countdown'),
    PremiumFeatureItem(28, 'Time', 'Earn Bonus Time Mode', 'Reward completed chores or quizzes with minutes'),

    // Connectivity (29-36)
    PremiumFeatureItem(29, 'Connect', 'Same Wi-Fi Auto-Discovery', 'Instantly finds kids TV on local LAN'),
    PremiumFeatureItem(30, 'Connect', 'Free Room Code Cross-Network', 'Connect over mobile data with a shared room code'),
    PremiumFeatureItem(31, 'Connect', 'Remembered Room Code', 'Persists your room code across app restarts'),
    PremiumFeatureItem(32, 'Connect', 'Green / Red Glow Status Light', 'Pulsing green when connected, red when offline'),
    PremiumFeatureItem(33, 'Connect', 'Dual-Role Switcher', 'One APK works as Parent Server or Kids Client'),
    PremiumFeatureItem(34, 'Connect', 'Zero ADB Required', 'Works cleanly without developer debugging'),
    PremiumFeatureItem(35, 'Connect', 'Android 10 to 17 Ready', 'Compatible across modern TVs and phones'),
    PremiumFeatureItem(36, 'Connect', 'Multi-Network Fallback', 'Seamless switch between Wi-Fi and mobile data'),

    // AI & Diagnostics (37-43)
    PremiumFeatureItem(37, 'AI', 'Gemini Helium AI Agent', 'Built-in AI assistant with custom API key'),
    PremiumFeatureItem(38, 'AI', 'Remember Gemini API Key', 'Option to persist or keep key session-only'),
    PremiumFeatureItem(39, 'AI', 'AI Connection Troubleshooter', 'Instant diagnostics for stream & pairing issues'),
    PremiumFeatureItem(40, 'AI', 'AI Lock/Unlock Helper', 'Guided fix when accessibility permissions are off'),
    PremiumFeatureItem(41, 'AI', 'AI Audio Diagnostics', 'Checks mute, sample rate, and client volume'),
    PremiumFeatureItem(42, 'AI', 'Offline Smart Checklist', 'Works even when no API key is configured'),
    PremiumFeatureItem(43, 'AI', 'Natural Language Commands', 'Ask AI for quick parent control guidance'),

    // UI & Experience (44-50)
    PremiumFeatureItem(44, 'UI', 'Adaptive TV & Phone Layout', 'Optimizes layout for landscape TV or portrait phone'),
    PremiumFeatureItem(45, 'UI', 'Dark Cinema Theme', 'Eye-friendly dark interface for night viewing'),
    PremiumFeatureItem(46, 'UI', 'Touch-to-Tap Remote Control', 'Tap live preview to send remote taps'),
    PremiumFeatureItem(47, 'UI', 'Quick D-Pad Controls', 'Responsive navigation buttons for TV boxes'),
    PremiumFeatureItem(48, 'UI', 'Night Volume Cap', 'Prevents loud audio late at night'),
    PremiumFeatureItem(49, 'UI', 'Activity Status Log', 'Tracks recent lock, timer, and connect events'),
    PremiumFeatureItem(50, 'UI', 'Zero-Ads Clean Experience', 'No ads, no popups, no tracking'),
  ];

  List<String> get _categories => ['All', 'Streaming', 'Safety', 'Time', 'Connect', 'AI', 'UI'];

  @override
  Widget build(BuildContext context) {
    final filtered = _features.where((f) {
      final matchesCat = _selectedCategory == 'All' || f.category == _selectedCategory;
      final q = _query.trim().toLowerCase();
      final matchesQ = q.isEmpty ||
          f.title.toLowerCase().contains(q) ||
          f.subtitle.toLowerCase().contains(q);
      return matchesCat && matchesQ;
    }).toList();
    final enabledCount = _features.where((f) => f.enabled).length;

    return Scaffold(
      appBar: AppBar(
        title: Text('50 Premium Features ($enabledCount/50)'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search premium features...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              children: _categories.map((cat) {
                final selected = _selectedCategory == cat;
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Text(cat),
                    selected: selected,
                    onSelected: (_) => setState(() => _selectedCategory = cat),
                  ),
                );
              }).toList(),
            ),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final item = filtered[i];
                return SwitchListTile(
                  value: item.enabled,
                  onChanged: (v) => setState(() => item.enabled = v),
                  title: Text('${item.id}. ${item.title}'),
                  subtitle: Text('${item.category} • ${item.subtitle}'),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
