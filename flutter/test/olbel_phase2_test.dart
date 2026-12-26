import 'package:flutter_hbb/common/error_translator.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Phase 2 ErrorTranslator', () {
    test('translates offline, wrong password, rejection and relay errors to Chinese', () {
      final offline = ErrorTranslator.translateConnectionError(
        title: 'Connection Error',
        text: 'Remote desktop is offline',
        peerId: '123456789',
      );
      expect(offline.title, '对方设备离线');
      expect(offline.retryable, isFalse);
      expect(offline.diagnosticSummary, isNot(contains('123456789')));
      expect(offline.diagnosticSummary, isNot(contains('12***89')));

      final wrongPwd = ErrorTranslator.translateConnectionError(
        title: 'Login Error',
        text: 'Wrong Password',
      );
      expect(wrongPwd.title, '密码错误');
      expect(wrongPwd.retryable, isFalse);

      final rejected = ErrorTranslator.translateConnectionError(
        title: 'Connection Error',
        text: 'Closed manually by the peer',
      );
      expect(rejected.retryable, isFalse);
      expect(rejected.message, contains('主动断开'));

      final tlsErr = ErrorTranslator.translateConnectionError(
        title: 'Connection Error',
        text: 'WebSocket error: TLS certificate invalid',
      );
      expect(tlsErr.title, '中转服务器暂时无法连接');
      expect(tlsErr.retryable, isFalse);

      final reset = ErrorTranslator.translateConnectionError(
        title: 'Connection Error',
        text: 'Reset by the peer',
      );
      expect(reset.title, '网络连接中断');
      expect(reset.retryable, isTrue);
    });
  });

  group('Phase 2 PeerOnlineState & lastConnectedAt', () {
    test('defaults to unknown online state until queried', () {
      final p = Peer.fromJson({
        'id': '123456789',
        'note': '办公室 Mac',
        'last_connected_at': '1700000000',
      });
      expect(p.onlineState, PeerOnlineState.unknown);
      expect(p.online, isFalse);
      expect(p.note, '办公室 Mac');
      expect(p.lastConnectedAt, 1700000000);

      final copied = Peer.copy(p);
      expect(copied.onlineState, PeerOnlineState.unknown);
      expect(copied.lastConnectedAt, 1700000000);

      p.online = true;
      expect(p.onlineState, PeerOnlineState.online);
      p.online = false;
      expect(p.onlineState, PeerOnlineState.offline);
    });

    test('formats relative last connected times cleanly', () {
      final now = DateTime(2026, 12, 26, 12, 0);
      final justNow =
          now.subtract(const Duration(seconds: 30)).millisecondsSinceEpoch ~/
              1000;
      final minsAgo =
          now.subtract(const Duration(minutes: 15)).millisecondsSinceEpoch ~/
              1000;
      final hoursAgo =
          now.subtract(const Duration(hours: 3)).millisecondsSinceEpoch ~/ 1000;
      final yesterday = DateTime(2026, 12, 25, 9, 5).millisecondsSinceEpoch ~/
          1000;
      expect(formatLastConnected(0, now: now), '');
      expect(formatLastConnected(justNow, now: now), '刚刚');
      expect(formatLastConnected(minsAgo, now: now), '15 分钟前');
      expect(formatLastConnected(hoursAgo, now: now), '3 小时前');
      expect(formatLastConnected(yesterday, now: now), '昨天 09:05');
    });
  });
}
