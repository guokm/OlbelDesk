import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/error_translator.dart';
import 'package:flutter_hbb/desktop/widgets/close_transfers_dialog.dart';
import 'package:flutter_hbb/desktop/widgets/shortcut_policy.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('further clicks join the window that is opening', () async {
    final running = <String, Future<int>>{};
    var opened = 0;
    final gate = Completer<void>();
    Future<int> open(String key) => joinRunning(running, key, () async {
          final id = ++opened;
          await gate.future;
          return id;
        });
    final clicks = [open('a'), open('a'), open('b'), open('a')];
    gate.complete();
    expect(await Future.wait(clicks), [1, 1, 2, 1]);
    expect(running, isEmpty);
    await open('a');
    expect(opened, 3);
    // A failure must not block the next try.
    await expectLater(
        joinRunning(running, 'a', () async => throw StateError('x')),
        throwsStateError);
    expect(running, isEmpty);
  });

  test('zoom steps and shortcut policy', () {
    const steps = [50, 100, 150, 200];
    expect(nextZoom(100, true, steps), 150);
    expect(nextZoom(97, true, steps), 100);
    expect(nextZoom(100, false, steps), 50);
    expect(nextZoom(10, false, steps), 50);
    expect(nextZoom(900, true, steps), 200);
    String at(ShortcutPolicy p, bool f) => p.inputSource(fullscreen: f);
    expect(at(ShortcutPolicy.auto, true), 'Input source 1');
    expect(at(ShortcutPolicy.auto, false), 'Input source 2');
    expect(at(ShortcutPolicy.local, true), 'Input source 2');
    expect(at(ShortcutPolicy.remote, false), 'Input source 1');
  });

  test('Mac keyboard falls back to window input without both permissions', () {
    for (final monitor in [false, true]) {
      for (final control in [false, true]) {
        String source(String requested) => effectiveMacInputSource(requested,
            canMonitor: monitor, canControl: control);
        expect(source('Input source 1'),
            monitor && control ? 'Input source 1' : 'Input source 2');
        expect(source('Input source 2'), 'Input source 2');
      }
    }
  });

  test('the report names no device, server, person or key', () {
    final report = ErrorTranslator.buildDiagnosticInfo(
        title: 'Connection Error',
        peerId: '123456789',
        rawError: 'Failed to connect wss://desk.example.com/ws/id for 123456789 '
            'via 203.0.113.9:21117 and [2001:db8::1] at desk.example.com:443 '
            'file /Users/alice/x C:\\Users\\bob\\y id 987 654 321 '
            'key 1thwqe0mz9QABCDEFGHIJKLMNOPQRSTUVWXYZabc4kE=',
        details: ['延迟: 80ms']);
    for (final secret in [
      '123456789', '987 654 321', 'example', '203.0.113', '2001:db8',
      'alice', 'bob', '1thwqe0mz9' //
    ]) {
      expect(report, isNot(contains(secret)), reason: secret);
    }
    expect(report, contains('延迟: 80ms'));
    expect(ErrorTranslator.redact('Timeout after 3000 ms, os error 104'),
        'Timeout after 3000 ms, os error 104');
  });

  test('connection steps show measured values only', () {
    final d = QualityMonitorData();
    expect(d.connectSteps, isEmpty);
    d.stages = '{"dns":3,"signal":900,"peer":null,"relay":0,"login":700}';
    expect(d.connectSteps,
        [('域名解析', 3), ('连接信令服务器', 900), ('建立中继', 0), ('身份验证', 700)]);
    expect(d.reportLines.join('\n'), contains('未测到'));
    d.stages = 'broken';
    expect(d.connectSteps, isEmpty);
  });

  testWidgets('closing offers the background only where it works',
      (tester) async {
    CloseTransfers? picked;
    Future<void> show(bool background) async {
      await tester.pumpWidget(MaterialApp(
          home: Builder(
              builder: (context) => TextButton(
                  onPressed: () async => picked = await showDialog(
                      context: context,
                      builder: (_) => CloseTransfersDialog(
                          count: 2, background: background)),
                  child: const Text('go')))));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
    }

    await show(false);
    expect(find.text('后台继续传输'), findsNothing);
    await tester.tap(find.text('暂停并保留任务'));
    await tester.pumpAndSettle();
    expect(picked, CloseTransfers.keep);
    await show(true);
    await tester.tap(find.text('后台继续传输'));
    await tester.pumpAndSettle();
    expect(picked, CloseTransfers.background);
    await show(true);
    await tester.tap(find.text('不关闭'));
    await tester.pumpAndSettle();
    expect(picked, isNull);
  });
}
