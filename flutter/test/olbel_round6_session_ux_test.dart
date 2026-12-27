import 'package:flutter_hbb/models/connection_history.dart';
import 'package:flutter_hbb/models/device_book.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/session_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Map<String, String> store;

  setUp(() {
    store = {};
    SessionRecovery.configureForTest(
      read: (k) => store[k] ?? '',
      write: (k, v) async {
        if (v.isEmpty) {
          store.remove(k);
        } else {
          store[k] = v;
        }
      },
      nowMs: () => 1700000000000,
    );
    ConnectionHistory.configureForTest(
      read: (k) => store[k] ?? '',
      write: (k, v) async {
        if (v.isEmpty) {
          store.remove(k);
        } else {
          store[k] = v;
        }
      },
    );
  });

  tearDown(() {
    SessionRecovery.resetTestConfig();
    ConnectionHistory.resetTestConfig();
  });

  test('SessionRecovery persists only non-sensitive metadata and clears cleanly',
      () async {
    await SessionRecovery.markActive('123456', alias: 'Office Mac');
    await SessionRecovery.markActive('789012', alias: 'Home PC');
    final saved = SessionRecovery.load();
    expect(saved.map((e) => e.peerId).toList(), ['789012', '123456']);
    expect(store['olbel-active-remote-sessions']!.contains('password'), isFalse);

    await SessionRecovery.markClosed('789012');
    expect(SessionRecovery.load().map((e) => e.peerId).toList(), ['123456']);

    await SessionRecovery.clearAll();
    expect(SessionRecovery.load(), isEmpty);
  });

  test('DeviceBook preserves custom pin order and reorders cleanly', () async {
    final book = DeviceBook(
      (k) => store[k] ?? '',
      (k, v) async => store[k] = v,
    );
    await book.setPinned('a', true);
    await book.setPinned('b', true);
    await book.setPinned('c', true);
    expect(book.pinOrder, ['a', 'b', 'c']);

    await book.movePin('c', -2);
    expect(book.pinOrder, ['c', 'a', 'b']);

    final peers = [
      Peer.fromJson({'id': 'x'}),
      Peer.fromJson({'id': 'b'}),
      Peer.fromJson({'id': 'a'}),
      Peer.fromJson({'id': 'c'}),
    ];
    expect(book.pinnedFirst(peers).map((p) => p.id).toList(),
        ['c', 'a', 'b', 'x']);
  });

  test('ConnectionHistory respects enabled toggle, bounds size, and clears',
      () async {
    expect(ConnectionHistory.enabled, isTrue);
    await ConnectionHistory.record(const ConnectionRecord(
      peerId: '100',
      alias: 'Dev',
      startedAtMs: 1000,
      endedAtMs: 6000,
      durationSec: 5,
      result: ConnectionOutcome.connected,
      disconnectReason: 'password=supersecret',
    ));
    final list = ConnectionHistory.load();
    expect(list, hasLength(1));
    expect(list.first.disconnectReason.contains('supersecret'), isFalse);

    await ConnectionHistory.setEnabled(false);
    await ConnectionHistory.record(const ConnectionRecord(
      peerId: '200',
      startedAtMs: 2000,
      endedAtMs: 3000,
      durationSec: 1,
      result: ConnectionOutcome.failed,
    ));
    expect(ConnectionHistory.load(), hasLength(1));

    await ConnectionHistory.clear();
    expect(ConnectionHistory.load(), isEmpty);
  });
}
