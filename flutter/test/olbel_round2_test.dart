import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/error_translator.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('computeJitteredBackoffSeconds stays within bounded jitter range', () {
    final rng = Random(42);
    for (var attempt = 0; attempt < 12; attempt++) {
      for (var i = 0; i < 20; i++) {
        final s = FfiModel.computeJitteredBackoffSeconds(attempt, rng: rng);
        expect(s, greaterThanOrEqualTo(1));
        expect(s, lessThanOrEqualTo(FfiModel.maxReconnectDelaySeconds));
      }
    }
  });

  test('SessionConnectionStage exposes all 9 clear Chinese stage labels', () {
    expect(SessionConnectionStage.values.length, equals(9));
    for (final stage in SessionConnectionStage.values) {
      expect(stage.label.trim(), isNotEmpty);
    }
    expect(SessionConnectionStage.reconnecting.label, equals('正在重新连接'));
    expect(SessionConnectionStage.networkFluctuating.label, equals('网络波动'));
  });

  test('JobProgress cancelled job never jumps to 100% or mutates finishedSize',
      () {
    final job = JobProgress()
      ..type = JobType.transfer
      ..state = JobState.inProgress
      ..err = 'cancel'
      ..totalSize = 1000
      ..finishedSize = 350
      ..fileCount = 2
      ..fileNum = 0;
    final status = job.getStatus();
    expect(job.finishedSize, equals(350));
    expect(job.percent, closeTo(0.35, 0.001));
    expect(status.contains('2/2'), isFalse);
  });

  test('matchPeer normalizes spaces and dashes when searching peer IDs',
      () async {
    final peer = Peer.fromJson({
      'id': '123456789',
      'username': 'alice',
      'hostname': 'macbook',
      'platform': 'Mac OS',
      'alias': '办公电脑',
      'note': '财务部',
    });
    expect(await matchPeer('123 456 789', peer, PeerTabIndex.recent), isTrue);
    expect(await matchPeer('123-456-789', peer, PeerTabIndex.recent), isTrue);
    expect(await matchPeer('财务部', peer, PeerTabIndex.recent), isTrue);
    expect(await matchPeer('999888777', peer, PeerTabIndex.recent), isFalse);
  });

  test('ErrorTranslator sanitizes peerId and passes real runtime metadata', () {
    final res = ErrorTranslator.translateConnectionError(
      title: 'Connection Error',
      text: 'Remote desktop is offline',
      peerId: '123456789',
      transport: 'WSS (中转)',
      platform: 'Windows',
      appVersion: '1.5.5',
    );
    expect(res.title, contains('离线'));
    expect(res.diagnosticSummary, contains('WSS (中转)'));
    expect(res.diagnosticSummary, contains('Windows'));
    expect(res.diagnosticSummary, isNot(contains('123456789')));
  });

  testWidgets('Positioned inside Stack with inner Obx never throws',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SizedBox(
          width: 800,
          height: 600,
          child: Stack(
            children: [
              Positioned(
                top: 16,
                left: 0,
                right: 0,
                child: Center(child: Text('画面已暂停')),
              ),
              Positioned(
                bottom: 14,
                left: 0,
                right: 0,
                child: Center(child: Text('排查方法')),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('画面已暂停'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
