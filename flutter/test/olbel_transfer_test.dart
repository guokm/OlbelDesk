import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/transfer_history_dialog.dart';
import 'package:flutter_hbb/models/transfer_history.dart';
import 'package:flutter_hbb/utils/event_loop.dart';
import 'package:flutter_test/flutter_test.dart';

class _Event extends BaseEvent<int, int> {
  final Future<void> Function() work;
  _Event(this.work) : super(0, 0);
  @override
  EventCallback<int>? findCallback(int type) => (_) => work();
}

class _Loop extends BaseEventLoop<int, int> {}

TransferRecord record(int i, [TransferResult r = TransferResult.done]) =>
    TransferRecord(
        time: DateTime.fromMillisecondsSinceEpoch(i),
        peerId: '123',
        download: i.isEven,
        localPath: '/tmp/$i',
        remotePath: 'C:\\$i',
        size: i,
        result: r);

void main() {
  test('finds a free name like a file manager does', () {
    expect(uniqueName('a.txt', []), 'a.txt');
    expect(uniqueName('a.txt', ['A.TXT']), 'a (1).txt');
    expect(uniqueName('a.txt', ['a.txt', 'a (1).txt']), 'a (2).txt');
    expect(uniqueName('.env', ['.env']), '.env (1)');
    expect(uniqueName('v1.2', ['v1.2'], isDir: true), 'v1.2 (1)');
    expect(uniqueName('README', ['README']), 'README (1)');
  });

  test('history survives damage, stays bounded, newest first', () {
    expect(TransferHistory.parse(''), isEmpty);
    expect(TransferHistory.parse('{broken'), isEmpty);
    expect(TransferHistory.parse('[{"time":1},5]'), isEmpty);
    var list = <TransferRecord>[];
    for (var i = 0; i < 250; i++) {
      list = TransferHistory.add(list, record(i));
    }
    expect(list, hasLength(TransferHistory.maxRecords));
    expect(list.first.size, 249);
    final back = TransferRecord.fromJson(list.first.toJson())!;
    expect(back.toJson(), list.first.toJson());
  });

  test('reveals without a shell', () {
    expect(revealCommand('/a b/c', 'macos').$2, ['-R', '/a b/c']);
    expect(revealCommand(r'C:\a b', 'windows').$2, [r'/select,C:\a b']);
    expect(revealCommand('/a/b', 'linux').$2, ['/a']);
  });

  testWidgets('a loop closed while handling an event leaves no timer',
      (tester) async {
    final loop = _Loop();
    await loop.onReady();
    var second = false;
    loop.pushEvent(_Event(() => loop.close()));
    loop.pushEvent(_Event(() async => second = true));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    expect(second, isFalse);
    // testWidgets fails if a timer is still pending here.
  });

  testWidgets('history dialog', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: TransferHistoryDialog(
            records: [record(2), record(3, TransferResult.failed)])));
    expect(find.text('/tmp/2'), findsOneWidget);
    expect(find.textContaining('失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
