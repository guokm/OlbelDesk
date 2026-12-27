import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/ad_banner.dart';
import 'package:flutter_hbb/desktop/widgets/ad_sidebar.dart';
import 'package:flutter_hbb/models/ad_model.dart';
import 'package:flutter_hbb/services/ad_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const hosts = 'ads.example.com,*.shop.example';
const configUrl = 'https://ads.example.com/ads.json';
final policy = AdUrlPolicy.fromList(hosts);
final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

Map<String, dynamic> ad(String id, [Map<String, dynamic> more = const {}]) => {
      'id': id,
      'placement': 'sidebar',
      'title': 'title $id',
      'url': 'https://www.shop.example/$id',
      ...more
    };

String config(List ads, [Map<String, dynamic> more = const {}]) =>
    jsonEncode({'version': 1, 'enabled': true, 'ads': ads, ...more});

class MemoryStore implements AdStore {
  final files = <String, Uint8List>{};
  @override
  Future<Uint8List?> read(String name) async => files[name];
  @override
  Future<void> write(String name, List<int> bytes) async =>
      files[name] = Uint8List.fromList(bytes);
  @override
  Future<void> delete(String name) async => files.remove(name);
  @override
  Future<List<String>> list() async => files.keys.toList();
}

class Bench {
  var time = DateTime(2026, 6, 1, 12);
  final store = MemoryStore();
  final requests = <http.BaseRequest>[];
  final opened = <Uri>[];
  final services = <AdService>[];
  Future<http.Response> Function(http.Request) handler;
  Bench(this.handler);

  AdService service(
      {bool enabled = true,
      String url = configUrl,
      String allowed = hosts,
      String builtin = ''}) {
    final s = AdService(
      settings:
          AdSettings(
              enabled: enabled,
              configUrl: url,
              allowedHosts: allowed,
              builtin: builtin),
      store: store,
      platform: 'macos',
      version: '1.5.5',
      now: () => time,
      newClient: () => MockClient((r) {
        requests.add(r);
        return handler(r);
      }),
      openUrl: (u) async {
        opened.add(u);
        return true;
      },
    );
    services.add(s);
    addTearDown(s.dispose);
    return s;
  }
}

http.Response json(String body) => http.Response.bytes(utf8.encode(body), 200);

void main() {
  group('URL policy', () {
    test('accepts https on listed hosts only', () {
      for (final ok in [
        'https://ads.example.com/a.png?x=1',
        'https://ADS.example.com:443/a',
        'https://www.shop.example/',
        'https://a.b.shop.example/'
      ]) {
        expect(policy.check(ok), isNotNull, reason: ok);
      }
      for (final bad in [
        'http://ads.example.com/',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,x',
        'olbel://connect/123',
        '//ads.example.com/',
        'https://ads.example.com.evil.com/',
        'https://evil.com/ads.example.com',
        'https://ads.example.com@evil.com/',
        'https://user@ads.example.com/',
        r'https://evil.com\@ads.example.com/',
        'https://ads.example.com:8443/',
        'https://shop.example/',
        'https://xshop.example/',
        'https://127.0.0.1/',
        'https://localhost/',
        'https://ads.example.com/\nx',
        '',
        null
      ]) {
        expect(policy.check(bad), isNull, reason: '$bad');
      }
    });

    test('ignores unusable whitelist entries', () {
      final p = AdUrlPolicy.fromList('*, com, 10.0.0.1, https://x.com, ok.com');
      expect(p.hosts, {'ok.com'});
    });
  });

  test('compares versions by number', () {
    expect(compareVersions('1.10', '1.9'), 1);
    expect(compareVersions('1.5', '1.5.0'), 0);
    expect(compareVersions('1.5.5-2', '1.5.5'), 0);
    expect(compareVersions('1.5.4', '1.5.5'), -1);
  });

  group('configuration', () {
    test('the published example is valid for its own hosts', () {
      final c = AdConfig.parse(
          File('../config/desktop-ads.example.json').readAsStringSync(),
          AdUrlPolicy.fromList('ads.example.com,www.example.com'));
      expect(c.enabled, isTrue);
      expect(c.skipped, isEmpty);
      expect(c.ads.map((a) => a.id), ['sidebar-example', 'home-banner-example']);
    });

    test('sorts by priority and skips bad entries alone', () {
      final c = AdConfig.parse(
          config([
            ad('low'),
            ad('high', {'priority': 9}),
            ad('high'),
            ad('js', {'url': 'javascript:alert(1)'}),
            ad('img', {'image': 'http://ads.example.com/a.png'}),
            ad('place', {'placement': 'popup'}),
            ad('zone', {'start': '2026-01-01T00:00:00'}),
            ad('order', {
              'start': '2026-02-01T00:00:00Z',
              'end': '2026-01-01T00:00:00Z'
            }),
            ad('long', {'title': 'x' * 41}),
            ad('off', {'enabled': false}),
            'text',
          ]),
          policy);
      expect(c.ads.map((a) => a.id), ['high', 'low']);
      expect(c.skipped, hasLength(8));
    });

    test('is off unless it says on, and refresh is bounded', () {
      expect(AdConfig.parse('{"version":1,"ads":[]}', policy).enabled, isFalse);
      Duration refresh(Object? m) =>
          AdConfig.parse(config([], {'refresh_minutes': m}), policy).refresh;
      expect(refresh(null), const Duration(hours: 1));
      expect(refresh(0), const Duration(minutes: 15));
      expect(refresh(999999), const Duration(hours: 24));
    });

    test('rejects unusable documents', () {
      for (final bad in [
        '',
        '<html>',
        '[]',
        '{"version":2,"ads":[]}',
        '{"version":1,"ads":{}}',
        config([for (var i = 0; i < 51; i++) ad('a$i')])
      ]) {
        expect(() => AdConfig.parse(bad, policy), throwsFormatException);
      }
    });

    test('limits by time, platform and version', () {
      bool active(Map<String, dynamic> m, [String t = '2026-06-01T00:00:00Z']) =>
          AdConfig.parse(config([ad('a', m)]), policy).ads.single.isActive(
              now: DateTime.parse(t), platform: 'macos', version: '1.5.5');
      expect(active({}), isTrue);
      expect(active({'start': '2026-06-01T08:00:00+08:00'}), isTrue);
      expect(active({'start': '2026-06-01T08:00:01+08:00'}), isFalse);
      expect(active({'end': '2026-06-01T00:00:00Z'}), isFalse);
      expect(active({'platforms': ['windows']}), isFalse);
      expect(active({'platforms': ['MacOS']}), isTrue);
      expect(active({'min_version': '1.5.5', 'max_version': '1.5.5'}), isTrue);
      expect(active({'min_version': '1.6'}), isFalse);
      expect(active({'max_version': '1.5.4'}), isFalse);
    });
  });

  group('service', () {
    test('makes no request unless fully configured', () async {
      final b = Bench((_) async => json(config([ad('a')])));
      for (final s in [
        b.service(enabled: false),
        b.service(url: ''),
        b.service(url: 'http://ads.example.com/ads.json'),
        b.service(allowed: ''),
        b.service(allowed: 'other.com'),
      ]) {
        expect(s.isConfigured, isFalse);
        await s.start();
        expect(s.adFor(AdPlacement.sidebar), isNull);
      }
      expect(b.requests, isEmpty);
    });

    test('loads, sends nothing personal, opens the browser on a click only',
        () async {
      final b = Bench((_) async => json(config([ad('a')])));
      final s = b.service();
      await s.start();
      final a = s.adFor(AdPlacement.sidebar)!;
      expect(s.adFor(AdPlacement.homeBanner), isNull);
      expect(b.requests.single.url.toString(), configUrl);
      expect(b.requests.single.headers, isEmpty);
      expect(b.opened, isEmpty);
      await s.open(a);
      expect(b.opened.single, a.url);
    });

    test('a closed promotion stays away today, also after a restart', () async {
      final b = Bench((_) async => json(config([
            ad('a', {'priority': 2}),
            ad('b')
          ])));
      final s = b.service();
      await s.start();
      await s.dismiss(s.adFor(AdPlacement.sidebar)!);
      expect(s.adFor(AdPlacement.sidebar)!.id, 'b');
      final again = b.service();
      await again.start();
      expect(again.adFor(AdPlacement.sidebar)!.id, 'b');
      b.time = b.time.add(const Duration(days: 1));
      expect(again.adFor(AdPlacement.sidebar)!.id, 'a');
    });

    test('remote switch off hides at once and clears the cache', () async {
      final b = Bench((_) async => json(config([ad('a')])));
      final s = b.service();
      await s.start();
      expect(b.store.files, contains('config.json'));
      var notified = 0;
      s.addListener(() => notified++);
      b.handler = (_) async => json(config([ad('a')], {'enabled': false}));
      await s.refresh();
      expect(s.adFor(AdPlacement.sidebar), isNull);
      expect(notified, greaterThan(0));
      expect(b.store.files, isEmpty);
    });

    test('uses the cache while offline, for a day at most', () async {
      final b = Bench((_) async => json(config([ad('a')])));
      await b.service().start();
      b.handler = (_) async => throw const SocketException('down');
      final offline = b.service();
      await offline.start();
      expect(offline.adFor(AdPlacement.sidebar)!.id, 'a');
      b.time = b.time.add(const Duration(hours: 25));
      final later = b.service();
      await later.start();
      expect(later.adFor(AdPlacement.sidebar), isNull);
      expect(b.store.files, isEmpty);
    });

    test('a cached entry must pass the present whitelist', () async {
      final b = Bench((_) async => json(config([ad('a')])));
      await b.service().start();
      b.handler = (_) async => throw const SocketException('down');
      final s = b.service(allowed: 'ads.example.com');
      await s.start();
      expect(s.adFor(AdPlacement.sidebar), isNull);
    });

    test('broken cache files do not matter', () async {
      final b = Bench((_) async => json(config([ad('a')])));
      b.store.files['config.json'] = Uint8List.fromList([1, 2, 255]);
      b.store.files['dismissed.json'] = Uint8List.fromList(utf8.encode('{'));
      final s = b.service();
      await s.start();
      expect(s.adFor(AdPlacement.sidebar), isNotNull);
    });

    test('survives every kind of bad answer', () async {
      for (final handler in <Future<http.Response> Function(http.Request)>[
        (_) async => http.Response('oops', 500),
        (_) async => http.Response('gone', 404),
        (_) async => json('<html>'),
        (_) async => http.Response.bytes([0xff, 0xfe, 0x00], 200),
        (_) async => json('{"x":"${'a' * (65 << 10)}"}'),
        (_) async => throw const SocketException('dns'),
        (_) async => throw const HandshakeException('certificate'),
      ]) {
        final s = Bench(handler).service();
        await s.start();
        expect(s.adFor(AdPlacement.sidebar), isNull);
      }
    });

    testWidgets('gives up on a silent server after five seconds',
        (tester) async {
      final b = Bench((_) => Completer<http.Response>().future);
      final s = b.service();
      var done = false;
      s.start().then((_) => done = true);
      await tester.pump(const Duration(milliseconds: 4900));
      expect(done, isFalse);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(done, isTrue);
      expect(s.adFor(AdPlacement.sidebar), isNull);
      s.stop();
    });

    test('checks every redirect', () async {
      http.Response to(String url) =>
          http.Response('', 302, headers: {'location': url});
      final good = Bench((r) async => r.url.path == '/ads.json'
          ? to('/v2.json')
          : json(config([ad('a')])));
      final s = good.service();
      await s.start();
      expect(s.adFor(AdPlacement.sidebar), isNotNull);
      for (final target in [
        'https://evil.com/ads.json',
        'http://ads.example.com/ads.json',
        'file:///etc/passwd'
      ]) {
        final b = Bench((r) async => to(target));
        final s = b.service();
        await s.start();
        expect(b.requests, hasLength(1), reason: target);
        expect(s.adFor(AdPlacement.sidebar), isNull);
      }
      final loop = Bench((r) async => to(configUrl));
      await loop.service().start();
      expect(loop.requests, hasLength(3));
    });

    test('keeps real images only and deletes unused ones', () async {
      final b = Bench((r) async => switch (r.url.path) {
            '/ads.json' => json(config([
                ad('good', {'image': 'https://ads.example.com/good.png'}),
                ad('svg', {'image': 'https://ads.example.com/a.svg'}),
                ad('big', {'image': 'https://ads.example.com/big.png'}),
              ])),
            '/good.png' => http.Response.bytes(png, 200),
            '/big.png' =>
              http.Response.bytes([...png, ...Uint8List(1 << 20)], 200),
            _ => http.Response('<svg onload="x"/>', 200)
          });
      final s = b.service();
      await s.start();
      final config0 = AdConfig.parse(
          jsonDecode(utf8.decode(b.store.files['config.json']!))['config'],
          policy);
      expect({for (final a in config0.ads) a.id: s.imageOf(a) != null},
          {'good': true, 'svg': false, 'big': false});
      b.handler = (_) async => json(config([ad('a')]));
      await s.refresh();
      expect(b.store.files.keys, ['config.json']);
    });

    group('built-in promotions', () {
      final packed = base64Encode(utf8.encode(config([ad('packed')])));
      String? shown(AdService s) => s.adFor(AdPlacement.sidebar)?.id;

      test('are shown without a server, without any request', () async {
        final b = Bench((_) async => json(config([ad('a')])));
        final s = b.service(url: '', builtin: packed);
        expect(s.isConfigured, isTrue);
        await s.start();
        expect(shown(s), 'packed');
        expect(b.requests, isEmpty);
        await s.dismiss(s.adFor(AdPlacement.sidebar)!);
        expect(shown(s), isNull);
        s.stop();
        b.time = b.time.add(const Duration(days: 1));
        expect(shown(s), isNull);
      });

      test('stay while the server has none, and give way to its own', () async {
        var answer = http.Response('', 404);
        final b = Bench((_) async => answer);
        final s = b.service(builtin: packed);
        await s.start();
        expect(shown(s), 'packed');
        answer = json(config([ad('remote')]));
        await s.refresh();
        expect(shown(s), 'remote');
        answer = http.Response('', 404);
        await s.refresh();
        expect(shown(s), 'packed');
      });

      test('are hidden by the remote switch, also offline later', () async {
        var online = true;
        final b = Bench((_) async => online
            ? json(config([], {'enabled': false}))
            : throw const SocketException('offline'));
        final s = b.service(builtin: packed);
        await s.start();
        expect(shown(s), isNull);
        s.stop();
        online = false;
        final again = b.service(builtin: packed);
        await again.start();
        expect(shown(again), isNull);
      });

      test('need the switch and an allowed target', () {
        final b = Bench((_) async => json(''));
        expect(b.service(enabled: false, url: '', builtin: packed).isConfigured,
            isFalse);
        expect(
            b.service(url: '', allowed: 'other.com', builtin: packed)
                .isConfigured,
            isFalse);
        expect(b.service(url: '', builtin: 'e30=').isConfigured, isFalse);
        expect(b.service(url: '', builtin: '%').isConfigured, isFalse);
      });
    });

    testWidgets('refreshes hourly and stops when stopped', (tester) async {
      final b = Bench((_) async => json(config([ad('a')])));
      final s = b.service();
      await s.start();
      await tester.pump(const Duration(minutes: 59));
      expect(b.requests, hasLength(1));
      await tester.pump(const Duration(minutes: 2));
      expect(b.requests, hasLength(2));
      s.stop();
      expect(s.adFor(AdPlacement.sidebar), isNull);
      await tester.pump(const Duration(hours: 5));
      expect(b.requests, hasLength(2));
    });

    test('stores files in its directory only', () async {
      final dir = await Directory.systemTemp.createTemp('ads');
      addTearDown(() => dir.delete(recursive: true));
      final store = DirectoryAdStore(() async => Directory('${dir.path}/x'));
      expect(await store.read('config.json'), isNull);
      await store.write('config.json', [1, 2]);
      expect(await store.list(), ['config.json']);
      await store.delete('config.json');
      expect(await store.list(), isEmpty);
    });
  });

  group('widgets', () {
    Future<AdService> started(Bench b) async {
      final s = b.service();
      await s.start();
      return s;
    }

    Widget app(Widget child, {double height = 300, bool dark = false}) =>
        MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            home: Scaffold(
                body: Center(
                    child:
                        SizedBox(width: 168, height: height, child: child))));

    testWidgets('sidebar: labelled, opens, closes, yields to small windows',
        (tester) async {
      final b = Bench((_) async => json(config([
            ad('a', {'title': '标题' * 20, 'description': '说明' * 60})
          ])));
      final s = await started(b);
      for (final dark in [false, true]) {
        await tester.pumpWidget(app(AdSidebar(service: s), dark: dark));
        expect(find.text('推广'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(app(AdSidebar(service: s), height: 156));
      expect(tester.takeException(), isNull);
      expect(find.text('推广'), findsOneWidget);
      expect(find.textContaining('说明'), findsOneWidget);
      // A single line in small windows, still labelled and closable.
      for (final h in [155.0, 52.0]) {
        await tester.pumpWidget(app(AdSidebar(service: s), height: h));
        expect(tester.takeException(), isNull);
        expect(find.text('推广'), findsOneWidget);
        expect(find.textContaining('标题'), findsOneWidget);
        expect(find.textContaining('说明'), findsNothing);
        expect(find.byTooltip('今天不再显示'), findsOneWidget);
      }
      await tester.tap(find.textContaining('标题'));
      await tester.pump();
      expect(b.opened, hasLength(1));
      b.opened.clear();
      await tester.pumpWidget(app(AdSidebar(service: s), height: 51));
      expect(find.text('推广'), findsNothing);
      await tester.pumpWidget(app(AdSidebar(service: s)));
      await tester.tap(find.textContaining('标题'));
      await tester.pump();
      expect(b.opened, hasLength(1));
      await tester.tap(find.byTooltip('今天不再显示'));
      await tester.pump();
      expect(find.text('推广'), findsNothing);
      expect(b.opened, hasLength(1));
      s.stop();
    });

    testWidgets('banner takes no space without a promotion', (tester) async {
      final b = Bench((_) async => json(config([
            ad('a', {'placement': 'home_banner', 'button': '查看'})
          ])));
      final s = await started(b);
      Widget page() => MaterialApp(
          home: Scaffold(
              body: Column(children: [
            const Expanded(child: SizedBox(key: Key('content'))),
            AdBanner(service: s, margin: const EdgeInsets.all(16))
          ])));
      await tester.pumpWidget(page());
      expect(tester.getSize(find.byKey(const Key('content'))).height, 504);
      await tester.tap(find.byTooltip('今天不再显示'));
      await tester.pump();
      expect(tester.getSize(find.byKey(const Key('content'))).height, 600);
      s.stop();
    });

    testWidgets('an image that cannot be decoded leaves the text',
        (tester) async {
      final broken = Uint8List.fromList([...png.take(8), 1, 2, 3]);
      final b = Bench((r) async => r.url.path == '/ads.json'
          ? json(config([
              ad('a', {'image': 'https://ads.example.com/a.png'})
            ]))
          : http.Response.bytes(broken, 200));
      final s = await started(b);
      await tester.runAsync(() async {
        await tester.pumpWidget(app(AdSidebar(service: s)));
        await Future.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
      expect(find.text('title a'), findsOneWidget);
      expect(tester.takeException(), isNull);
      s.stop();
    });
  });
}
