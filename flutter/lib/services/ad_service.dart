import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/ad_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Build-time settings, see docs/advertising.md. Promotions are off unless [enabled], with
/// [allowedHosts] and at least one of [configUrl] and [builtin].
class AdSettings {
  final bool enabled;
  final String configUrl;
  final String allowedHosts;

  /// A configuration packed into the app, as base64 of its JSON. Text only, no images. Shown
  /// while the one at [configUrl] is not there; a valid one from there always wins.
  final String builtin;

  const AdSettings(
      {required this.enabled,
      required this.configUrl,
      required this.allowedHosts,
      this.builtin = ''});

  static const fromEnvironment = AdSettings(
    enabled: bool.fromEnvironment('OLBEL_ADS_ENABLED'),
    configUrl: String.fromEnvironment('OLBEL_ADS_CONFIG_URL'),
    allowedHosts: String.fromEnvironment('OLBEL_ADS_ALLOWED_HOSTS'),
    builtin: String.fromEnvironment('OLBEL_ADS_BUILTIN'),
  );
}

/// Keeps the last configuration, its images and today's dismissals between runs.
abstract class AdStore {
  Future<Uint8List?> read(String name);
  Future<void> write(String name, List<int> bytes);
  Future<void> delete(String name);
  Future<List<String>> list();
}

class DirectoryAdStore implements AdStore {
  final Future<Directory> Function() directory;
  Directory? _dir;

  DirectoryAdStore(this.directory);

  Future<File> _file(String name) async {
    assert(RegExp(r'^[a-z0-9_.-]+$').hasMatch(name));
    final dir = _dir ??= await (await directory()).create(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  @override
  Future<Uint8List?> read(String name) async {
    final f = await _file(name);
    return await f.exists() ? await f.readAsBytes() : null;
  }

  @override
  Future<void> write(String name, List<int> bytes) async {
    // Never leave half a file behind when the app quits meanwhile.
    final f = await _file(name), tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
  }

  @override
  Future<void> delete(String name) async {
    final f = await _file(name);
    if (await f.exists()) await f.delete();
  }

  @override
  Future<List<String>> list() async {
    await _file('x');
    return [
      await for (final e in _dir!.list())
        if (e is File) e.uri.pathSegments.last
    ];
  }
}

class _Rejected implements Exception {
  final String reason;
  const _Rejected(this.reason);
  @override
  String toString() => reason;
}

/// Loads promotions and says which one to show. Nothing waits for it: every request runs in the
/// background, and every failure ends in no promotion.
///
/// Requests carry no identifier of the user or the computer.
class AdService extends ChangeNotifier {
  static const requestTimeout = Duration(seconds: 5);
  static const maxConfigBytes = 64 << 10;
  static const maxImageBytes = 1 << 20;
  static const maxRedirects = 2;

  /// How long a configuration stays in use while its server cannot be reached.
  static const cacheLifetime = Duration(hours: 24);

  static const _configFile = 'config.json';
  static const _dismissedFile = 'dismissed.json';
  static const _imagePrefix = 'image_';

  final AdStore store;
  final String platform;
  final String version;
  final DateTime Function() now;
  final http.Client Function() newClient;
  final Future<bool> Function(Uri) openUrl;
  final AdUrlPolicy policy;
  final Uri? configUrl;

  final AdConfig? _builtin;
  AdConfig? _config;

  /// What counts now. A downloaded configuration that says "off" hides the built-in one too.
  AdConfig? get _current => _config ?? _builtin;
  final _images = <String, Uint8List>{};
  Map<String, String> _dismissed = {};
  Timer? _refreshTimer;
  Timer? _boundaryTimer;
  Future<void>? _refreshing;
  bool _running = false;
  bool _disposed = false;

  AdService({
    required AdSettings settings,
    required this.store,
    required this.platform,
    required this.version,
    required this.openUrl,
    DateTime Function()? now,
    http.Client Function()? newClient,
  })  : now = now ?? DateTime.now,
        newClient = newClient ?? _defaultClient,
        policy = AdUrlPolicy.fromList(settings.allowedHosts),
        configUrl = settings.enabled
            ? AdUrlPolicy.fromList(settings.allowedHosts)
                .check(settings.configUrl)
            : null,
        _builtin = settings.enabled
            ? _parseBuiltin(
                settings.builtin, AdUrlPolicy.fromList(settings.allowedHosts))
            : null;

  static AdConfig? _parseBuiltin(String source, AdUrlPolicy policy) {
    if (source.isEmpty) return null;
    try {
      final config =
          AdConfig.parse(utf8.decode(base64Decode(source)), policy);
      return config.enabled && config.ads.isNotEmpty ? config : null;
    } on FormatException catch (e) {
      debugPrint('Promotions: built-in configuration rejected: ${e.message}');
      return null;
    }
  }

  static http.Client _defaultClient() => IOClient(HttpClient()
    ..connectionTimeout = requestTimeout
    ..userAgent = 'olbel-desk');

  /// Whether this build can show promotions at all.
  bool get isConfigured => configUrl != null || _builtin != null;
  bool get isRunning => _running;

  /// Shows the cached promotions, then keeps them up to date until [stop].
  Future<void> start() async {
    if (!isConfigured || _running || _disposed) return;
    _running = true;
    try {
      await _loadCache();
    } catch (e) {
      debugPrint('Promotions: cache unusable: $e');
    }
    if (!_running) return;
    if (_builtin != null) _changed();
    if (configUrl != null) await refresh();
  }

  /// Hides everything and stops all requests. The dismissals stay.
  void stop() {
    _running = false;
    _refreshTimer?.cancel();
    _boundaryTimer?.cancel();
    _clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _running = false;
    _refreshTimer?.cancel();
    _boundaryTimer?.cancel();
    super.dispose();
  }

  /// The promotion to show in [placement], or null.
  Ad? adFor(AdPlacement placement) {
    final config = _current;
    if (!_running || config == null || !config.enabled) return null;
    final t = now();
    for (final ad in config.ads) {
      if (ad.placement == placement &&
          _dismissed[ad.id] != _day(t) &&
          ad.isActive(now: t, platform: platform, version: version)) {
        return ad;
      }
    }
    return null;
  }

  /// The image of [ad] once it is there. Until then, or when it failed, the text stands alone.
  Uint8List? imageOf(Ad ad) => ad.image == null ? null : _images['${ad.image}'];

  /// Hides [ad] for the rest of the day.
  Future<void> dismiss(Ad ad) async {
    final today = _day(now());
    _dismissed = {
      for (final e in _dismissed.entries)
        if (e.value == today) e.key: e.value,
      ad.id: today,
    };
    _changed();
    try {
      await store.write(_dismissedFile, utf8.encode(jsonEncode(_dismissed)));
    } catch (e) {
      debugPrint('Promotions: cannot save the dismissal: $e');
    }
  }

  /// Opens the target in the default browser. Only ever called for a click.
  Future<bool> open(Ad ad) async {
    if (!policy.allows(ad.url)) return false;
    try {
      return await openUrl(ad.url);
    } catch (e) {
      debugPrint('Promotions: cannot open the browser: $e');
      return false;
    }
  }

  Future<void> refresh() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<void> _refresh() async {
    if (!_running) return;
    _refreshTimer?.cancel();
    final client = newClient();
    try {
      final bytes = await _fetch(client, configUrl!, maxConfigBytes);
      if (!_running) return;
      final config = AdConfig.parse(utf8.decode(bytes), policy);
      for (final s in config.skipped) {
        debugPrint('Promotions: entry left out, $s');
      }
      if (!config.enabled || config.ads.isEmpty) {
        await _forget();
        if (_builtin != null && _running) {
          // Remembered, so that the built-in ones stay hidden after a restart without network.
          _config = config;
          _changed();
          await _save(bytes);
        }
      } else {
        _config = config;
        _changed();
        await _save(bytes);
        await _loadImages(client, config);
      }
    } on FormatException catch (e) {
      debugPrint('Promotions: configuration rejected: ${e.message}');
      await _forget();
    } on _Rejected catch (e) {
      debugPrint('Promotions: configuration refused: $e');
      await _forget();
    } catch (e) {
      // Offline or the server is down: keep what is cached for as long as it is valid.
      debugPrint('Promotions: cannot refresh: ${e.runtimeType}');
      if (!await _cacheIsFresh()) await _forget();
    } finally {
      client.close();
      if (_running) {
        _refreshTimer = Timer(
            _config?.refresh ?? AdConfig.defaultRefresh, () => refresh());
      }
    }
  }

  Future<void> _save(Uint8List config) => _guard(() => store.write(
      _configFile,
      utf8.encode(jsonEncode({
        'saved_at': now().toUtc().toIso8601String(),
        'config': utf8.decode(config),
      }))));

  /// GETs [url] within [requestTimeout] and [limit] bytes, checking every redirect itself.
  Future<Uint8List> _fetch(http.Client client, Uri url, int limit) =>
      _fetchUnbounded(client, url, limit).timeout(requestTimeout);

  Future<Uint8List> _fetchUnbounded(
      http.Client client, Uri url, int limit) async {
    for (var hop = 0;; hop++) {
      if (!policy.allows(url)) throw const _Rejected('host not allowed');
      final res = await client
          .send(http.Request('GET', url)..followRedirects = false);
      if (const {301, 302, 303, 307, 308}.contains(res.statusCode)) {
        final location = res.headers['location'];
        await res.stream.listen((_) {}).cancel();
        if (hop >= maxRedirects) throw const _Rejected('too many redirects');
        if (location == null) throw const _Rejected('redirect without target');
        final next = Uri.tryParse(location);
        if (next == null) throw const _Rejected('bad redirect');
        url = url.resolveUri(next);
        continue;
      }
      // Taken down on purpose, unlike a server that is having trouble.
      if (res.statusCode == 404 || res.statusCode == 410) {
        throw _Rejected('HTTP ${res.statusCode}');
      }
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode}');
      }
      if ((res.contentLength ?? 0) > limit) throw const _Rejected('too large');
      final out = BytesBuilder(copy: false);
      await for (final chunk in res.stream) {
        out.add(chunk);
        if (out.length > limit) throw const _Rejected('too large');
      }
      return out.takeBytes();
    }
  }

  Future<void> _loadImages(http.Client client, AdConfig config) async {
    final wanted = {
      for (final ad in config.ads)
        if (ad.image != null &&
            (ad.end == null || now().isBefore(ad.end!)) &&
            (ad.platforms.isEmpty || ad.platforms.contains(platform)))
          '${ad.image}': ad.image!
    };
    _images.removeWhere((url, _) => !wanted.containsKey(url));
    for (final MapEntry(key: key, value: url) in wanted.entries) {
      if (!_running) return;
      if (_images.containsKey(key)) continue;
      try {
        final bytes = await _fetch(client, url, maxImageBytes);
        if (!isSupportedImage(bytes)) throw const _Rejected('not an image');
        if (!_running) return;
        _images[key] = bytes;
        _changed();
        await _guard(() => store.write(imageFileName(key), bytes));
      } catch (e) {
        debugPrint('Promotions: image left out: $e');
      }
    }
    await _guard(() async {
      final keep = {for (final key in wanted.keys) imageFileName(key)};
      for (final name in await store.list()) {
        if (name.startsWith(_imagePrefix) && !keep.contains(name)) {
          await store.delete(name);
        }
      }
    });
  }

  /// PNG, JPEG or WebP by content. SVG is out: it can carry scripts and links.
  @visibleForTesting
  static bool isSupportedImage(Uint8List b) {
    bool at(int offset, List<int> magic) =>
        b.length >= offset + magic.length &&
        List.generate(magic.length, (i) => b[offset + i] == magic[i])
            .every((ok) => ok);
    return at(0, const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) ||
        at(0, const [0xff, 0xd8, 0xff]) ||
        (at(0, ascii.encode('RIFF')) && at(8, ascii.encode('WEBP')));
  }

  /// A stable name for the image at [url], FNV-1a in two 32-bit halves.
  @visibleForTesting
  static String imageFileName(String url) {
    String hash(int seed) {
      var h = seed;
      for (final c in utf8.encode(url)) {
        h = ((h ^ c) * 0x01000193) & 0xffffffff;
      }
      return h.toRadixString(16).padLeft(8, '0');
    }

    return '$_imagePrefix${hash(0x811c9dc5)}${hash(0x1000193)}';
  }

  Future<(DateTime, String)?> _readCache() async {
    final bytes = await store.read(_configFile);
    if (bytes == null || bytes.length > maxConfigBytes * 4) return null;
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map || json['config'] is! String) return null;
    final savedAt = DateTime.tryParse('${json['saved_at']}');
    return savedAt == null ? null : (savedAt, json['config'] as String);
  }

  bool _isFresh(DateTime savedAt) {
    final age = now().difference(savedAt);
    // A clock set back must not keep a configuration forever.
    return age < cacheLifetime && age > const Duration(hours: -1);
  }

  Future<bool> _cacheIsFresh() async {
    try {
      final cache = await _readCache();
      return cache != null && _isFresh(cache.$1);
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadCache() async {
    final dismissed = await store.read(_dismissedFile);
    if (dismissed != null) {
      final json = jsonDecode(utf8.decode(dismissed));
      if (json is Map) {
        _dismissed = {
          for (final e in json.entries)
            if (e.value is String) '${e.key}': e.value as String
        };
      }
    }
    final cache = await _readCache();
    if (cache == null) return;
    if (!_isFresh(cache.$1)) {
      await _forget();
      return;
    }
    // Checked again: the allowed hosts may have changed with an update of the app.
    final config = AdConfig.parse(cache.$2, policy);
    if (!_running) return;
    if (!config.enabled) {
      if (_builtin != null) _config = config;
      return;
    }
    for (final ad in config.ads) {
      if (ad.image == null) continue;
      final bytes = await store.read(imageFileName('${ad.image}'));
      if (bytes != null &&
          bytes.length <= maxImageBytes &&
          isSupportedImage(bytes)) {
        _images['${ad.image}'] = bytes;
      }
    }
    if (!_running) return;
    _config = config;
    _changed();
  }

  Future<void> _forget() async {
    _clear();
    await _guard(() async {
      for (final name in await store.list()) {
        if (name == _configFile || name.startsWith(_imagePrefix)) {
          await store.delete(name);
        }
      }
    });
  }

  void _clear() {
    _config = null;
    _images.clear();
    _changed();
  }

  void _changed() {
    if (_disposed) return;
    _scheduleBoundary();
    notifyListeners();
  }

  /// Wakes up when an ad starts or ends, or at midnight when dismissals expire.
  void _scheduleBoundary() {
    _boundaryTimer?.cancel();
    final config = _current;
    if (!_running || config == null) return;
    final t = now();
    final local = t.toLocal();
    var next = DateTime(local.year, local.month, local.day + 1);
    for (final ad in config.ads) {
      for (final edge in [ad.start, ad.end]) {
        if (edge != null && edge.isAfter(t) && edge.isBefore(next)) next = edge;
      }
    }
    _boundaryTimer = Timer(
        next.difference(t) + const Duration(milliseconds: 50), _changed);
  }

  static Future<void> _guard(Future<void> Function() work) async {
    try {
      await work();
    } catch (e) {
      debugPrint('Promotions: storage: $e');
    }
  }

  static String _day(DateTime t) {
    final d = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }
}
