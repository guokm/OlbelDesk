import 'dart:io';

import 'package:flutter_hbb/models/transfer_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Map<String, String> store;
  late String currentLaunchId;
  late int clockMs;

  setUp(() {
    store = {};
    currentLaunchId = 'launch-1';
    clockMs = 1700000000000;
    TransferHistory.configureForTest(
      read: (k) => store[k] ?? '',
      write: (k, v) async {
        if (v.isEmpty) {
          store.remove(k);
        } else {
          store[k] = v;
        }
      },
      launchId: () => currentLaunchId,
      nowMs: () => clockMs,
    );
  });

  tearDown(() => TransferHistory.resetTestConfig());

  TransferRecord makeRecord({
    required String peerId,
    required String localPath,
    String remotePath = '/remote/file.bin',
    bool download = false,
    bool isDir = false,
    bool showHidden = false,
    int size = 100,
    int? sourceSize,
    int? sourceMtimeMs,
    TransferResult result = TransferResult.done,
  }) =>
      TransferRecord(
        time: DateTime.fromMillisecondsSinceEpoch(clockMs),
        peerId: peerId,
        download: download,
        localPath: localPath,
        remotePath: remotePath,
        size: size,
        isDir: isDir,
        showHidden: showHidden,
        sourceSize: sourceSize,
        sourceMtimeMs: sourceMtimeMs,
        result: result,
      );

  test('legacy records without show_hidden default to false', () {
    final legacy = {
      'time': clockMs,
      'peer': '100',
      'download': false,
      'local': '/tmp/a',
      'remote': '/r/a',
      'size': 42,
      'dir': false,
      'remote_windows': false,
      'result': 'done',
    };
    final rec = TransferRecord.fromJson(legacy)!;
    expect(rec.showHidden, isFalse);

    final withHidden = TransferRecord.fromJson({...legacy, 'show_hidden': true})!;
    expect(withHidden.showHidden, isTrue);

    final hiddenDir = makeRecord(
      peerId: '100',
      localPath: '/tmp/.secret',
      isDir: true,
      showHidden: true,
    );
    expect(TransferRecord.fromJson(hiddenDir.toJson())!.showHidden, isTrue);
    expect(TransferRecord.fromJson(hiddenDir.toJson())!.isDir, isTrue);
  });

  test('concurrent repeat requests never overwrite each other and consume once',
      () async {
    await Future.wait([
      TransferHistory.request(makeRecord(peerId: 'peerA', localPath: '/a1')),
      TransferHistory.request(makeRecord(peerId: 'peerB', localPath: '/b1')),
      TransferHistory.request(
          makeRecord(peerId: 'peerA', localPath: '/a2', showHidden: true)),
    ]);

    final aFirst = await TransferHistory.takeRequestsForPeer('peerA');
    expect(aFirst.map((r) => r.localPath).toList(), ['/a1', '/a2']);
    expect(aFirst.map((r) => r.showHidden).toList(), [false, true]);

    // Second consume for peerA returns empty (single execution guarantee).
    expect(await TransferHistory.takeRequestsForPeer('peerA'), isEmpty);

    // peerB request was preserved untouched.
    final bFirst = await TransferHistory.takeRequestsForPeer('peerB');
    expect(bFirst.map((r) => r.localPath).toList(), ['/b1']);
    expect(await TransferHistory.takeRequestsForPeer('peerB'), isEmpty);
  });

  test('requests from prior launch, expired, clock rollback or corrupt JSON are dropped',
      () async {
    await TransferHistory.request(makeRecord(peerId: 'peerA', localPath: '/old'));

    // App restart changes launch ID.
    currentLaunchId = 'launch-2';
    expect(await TransferHistory.takeRequestsForPeer('peerA'), isEmpty);

    // Expired request (>120s).
    await TransferHistory.request(makeRecord(peerId: 'peerA', localPath: '/exp'));
    clockMs += TransferHistory.requestMaxAgeMs + 1;
    expect(await TransferHistory.takeRequestsForPeer('peerA'), isEmpty);

    // Clock rollback (age < 0).
    await TransferHistory.request(makeRecord(peerId: 'peerA', localPath: '/rb'));
    clockMs -= 5000;
    expect(await TransferHistory.takeRequestsForPeer('peerA'), isEmpty);

    // Corrupt JSON.
    store['olbel-transfer-requests-v2'] = '{not-valid-json';
    expect(await TransferHistory.takeRequestsForPeer('peerA'), isEmpty);
    expect(store['olbel-transfer-requests-v2'], isNull);
  });

  test('serialized record() preserves every concurrent history entry', () async {
    await Future.wait([
      for (var i = 0; i < 20; i++)
        TransferHistory.record(makeRecord(peerId: 'p$i', localPath: '/f$i', size: i)),
    ]);
    final loaded = TransferHistory.load();
    expect(loaded, hasLength(20));
    expect(loaded.map((r) => r.peerId).toSet(), hasLength(20));
  });

  test('checkUploadSource detects missing and modified files', () async {
    final dir = await Directory.systemTemp.createTemp('olbel_r6_src_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/sample.txt');
    await file.writeAsString('hello');
    final stat = await file.stat();

    final unchanged = checkUploadSource(makeRecord(
      peerId: '1',
      localPath: file.path,
      sourceSize: stat.size,
      sourceMtimeMs: stat.modified.millisecondsSinceEpoch,
    ));
    expect(unchanged.exists, isTrue);
    expect(unchanged.changed, isFalse);

    await file.writeAsString('hello world!!');
    final modified = checkUploadSource(makeRecord(
      peerId: '1',
      localPath: file.path,
      sourceSize: stat.size,
      sourceMtimeMs: stat.modified.millisecondsSinceEpoch,
    ));
    expect(modified.exists, isTrue);
    expect(modified.changed, isTrue);
    expect(modified.currentSize, 13);

    await file.delete();
    final missing = checkUploadSource(makeRecord(
      peerId: '1',
      localPath: file.path,
      sourceSize: stat.size,
      sourceMtimeMs: stat.modified.millisecondsSinceEpoch,
    ));
    expect(missing.exists, isFalse);
  });
}
