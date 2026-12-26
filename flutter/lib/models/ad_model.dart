import 'dart:convert';

/// Where a promotion may appear. Nowhere else: not in remote sessions, file transfer or dialogs.
enum AdPlacement {
  sidebar('sidebar'),
  homeBanner('home_banner'),
  about('about');

  const AdPlacement(this.key);
  final String key;

  static AdPlacement? parse(Object? key) {
    for (final p in values) {
      if (p.key == key) return p;
    }
    return null;
  }
}

/// Decides which URLs the promotion module may touch. Used for the configuration, images, click
/// targets and every redirect in between.
class AdUrlPolicy {
  /// Lower-case host names, or `*.example.com` for the subdomains of example.com.
  final Set<String> hosts;

  const AdUrlPolicy(this.hosts);

  factory AdUrlPolicy.fromList(String commaSeparated) => AdUrlPolicy({
        for (final h in commaSeparated.split(','))
          if (_isHostPattern(h.trim().toLowerCase())) h.trim().toLowerCase()
      });

  static final _host =
      RegExp(r'^(?:\*\.)?(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$');

  // Requires a dot and a non-numeric last label, so neither bare names nor IPv4 addresses pass.
  static bool _isHostPattern(String h) => h.length <= 253 && _host.hasMatch(h);

  /// The parsed URL, or null when it must not be used.
  Uri? check(String? raw) {
    if (raw == null || raw.length > 2048) return null;
    // Uri normalizes these away or keeps them where browsers read another host.
    if (raw.contains(RegExp(r'[\s\\\x00-\x1f\x7f]'))) return null;
    final uri = Uri.tryParse(raw);
    return uri != null && allows(uri) ? uri : null;
  }

  bool allows(Uri uri) {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    if (!_isHostPattern(host) || host.startsWith('*')) return false;
    if (hosts.contains(host)) return true;
    for (var dot = host.indexOf('.'); dot > 0; dot = host.indexOf('.', dot + 1)) {
      if (hosts.contains('*${host.substring(dot)}')) return true;
    }
    return false;
  }
}

/// Compares dotted versions number by number: 1.10 is newer than 1.9, 1.5 equals 1.5.0.
/// Anything after a dash or plus is ignored.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v
      .split(RegExp(r'[-+]'))
      .first
      .split('.')
      .map((p) => int.tryParse(p.trim()) ?? 0)
      .toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d.sign;
  }
  return 0;
}

class Ad {
  final String id;
  final AdPlacement placement;
  final int priority;
  final String title;
  final String description;
  final String button;
  final Uri? image;
  final Uri url;
  final DateTime? start;
  final DateTime? end;
  final Set<String> platforms;
  final String? minVersion;
  final String? maxVersion;

  const Ad({
    required this.id,
    required this.placement,
    required this.priority,
    required this.title,
    required this.description,
    required this.button,
    required this.image,
    required this.url,
    required this.start,
    required this.end,
    required this.platforms,
    required this.minVersion,
    required this.maxVersion,
  });

  bool isActive(
          {required DateTime now,
          required String platform,
          required String version}) =>
      (start == null || !now.isBefore(start!)) &&
      (end == null || now.isBefore(end!)) &&
      (platforms.isEmpty || platforms.contains(platform)) &&
      (minVersion == null || compareVersions(version, minVersion!) >= 0) &&
      (maxVersion == null || compareVersions(version, maxVersion!) <= 0);
}

/// The remote configuration. See docs/advertising.md for the format.
class AdConfig {
  static const maxAds = 50;
  static const minRefresh = Duration(minutes: 15);
  static const maxRefresh = Duration(hours: 24);
  static const defaultRefresh = Duration(hours: 1);

  final bool enabled;
  final Duration refresh;
  final List<Ad> ads;

  /// Entries left out, with the reason. For the log, so an operator can see why one is missing.
  final List<String> skipped;

  const AdConfig(
      {required this.enabled,
      required this.refresh,
      required this.ads,
      this.skipped = const []});

  /// Throws [FormatException] when the document as a whole is unusable. A bad entry is skipped
  /// without taking the others with it.
  factory AdConfig.parse(String source, AdUrlPolicy policy) {
    final Object? json;
    try {
      json = jsonDecode(source);
    } on FormatException {
      throw const FormatException('not JSON');
    }
    if (json is! Map<String, dynamic>) {
      throw const FormatException('not an object');
    }
    if (json['version'] != 1) throw const FormatException('unknown version');
    final list = json['ads'] ?? const [];
    if (list is! List || list.length > maxAds) {
      throw const FormatException('bad "ads"');
    }
    final minutes = json['refresh_minutes'];
    var refresh =
        minutes is int ? Duration(minutes: minutes) : defaultRefresh;
    if (refresh < minRefresh) refresh = minRefresh;
    if (refresh > maxRefresh) refresh = maxRefresh;

    final ads = <Ad>[], skipped = <String>[], ids = <String>{};
    for (final (i, item) in list.indexed) {
      try {
        final ad = _parseAd(item, policy);
        if (ad == null) continue;
        if (!ids.add(ad.id)) throw const FormatException('duplicate id');
        ads.add(ad);
      } on FormatException catch (e) {
        skipped.add('#$i: ${e.message}');
      }
    }
    // Highest priority first, a stable order otherwise.
    ads.sort((a, b) => b.priority != a.priority
        ? b.priority.compareTo(a.priority)
        : a.id.compareTo(b.id));
    // Off unless it says on.
    return AdConfig(
        enabled: json['enabled'] == true,
        refresh: refresh,
        ads: ads,
        skipped: skipped);
  }

  static final _id = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$');
  static final _controls = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');

  static String _text(Map item, String key, int max, {bool required = false}) {
    final v = item[key];
    if (v == null && !required) return '';
    if (v is! String) throw FormatException('"$key" is not text');
    final s = v.replaceAll(_controls, ' ').trim();
    if (required && s.isEmpty) throw FormatException('"$key" is empty');
    if (s.length > max) throw FormatException('"$key" is too long');
    return s;
  }

  static DateTime? _time(Map item, String key) {
    final v = item[key];
    if (v == null) return null;
    final t = v is String ? DateTime.tryParse(v) : null;
    // Without a zone the same ad would start at a different moment for each user.
    if (t == null || !t.isUtc) {
      throw FormatException('"$key" needs a time with a zone');
    }
    return t;
  }

  static String? _version(Map item, String key) {
    final v = item[key];
    if (v == null) return null;
    if (v is! String || !RegExp(r'^\d{1,5}(\.\d{1,5}){0,3}$').hasMatch(v)) {
      throw FormatException('bad "$key"');
    }
    return v;
  }

  static Ad? _parseAd(Object? item, AdUrlPolicy policy) {
    if (item is! Map) throw const FormatException('not an object');
    final enabled = item['enabled'] ?? true;
    if (enabled is! bool) throw const FormatException('bad "enabled"');
    if (!enabled) return null;
    final id = item['id'];
    if (id is! String || !_id.hasMatch(id)) {
      throw const FormatException('bad "id"');
    }
    final placement = AdPlacement.parse(item['placement']);
    if (placement == null) throw const FormatException('bad "placement"');
    final url = policy.check(item['url'] is String ? item['url'] : null);
    if (url == null) throw const FormatException('"url" is not allowed');
    Uri? image;
    if (item['image'] != null) {
      image = policy.check(item['image'] is String ? item['image'] : null);
      if (image == null) throw const FormatException('"image" is not allowed');
    }
    final priority = item['priority'] ?? 0;
    if (priority is! int) throw const FormatException('bad "priority"');
    final platforms = item['platforms'] ?? const [];
    if (platforms is! List || platforms.any((p) => p is! String)) {
      throw const FormatException('bad "platforms"');
    }
    final start = _time(item, 'start'), end = _time(item, 'end');
    if (start != null && end != null && !end.isAfter(start)) {
      throw const FormatException('"end" is not after "start"');
    }
    return Ad(
      id: id,
      placement: placement,
      priority: priority,
      title: _text(item, 'title', 40, required: true),
      description: _text(item, 'description', 120),
      button: _text(item, 'button', 12),
      image: image,
      url: url,
      start: start,
      end: end,
      platforms: {for (final p in platforms) (p as String).toLowerCase()},
      minVersion: _version(item, 'min_version'),
      maxVersion: _version(item, 'max_version'),
    );
  }
}
