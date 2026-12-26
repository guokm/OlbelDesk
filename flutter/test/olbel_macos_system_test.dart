import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/macos_system.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recognizes where the app runs from', () {
    AppLocation at(String p) => AppLocation.of(p, home: '/Users/me');
    const exe = 'OlbelDesk.app/Contents/MacOS/OlbelDesk';
    expect(at('/Applications/$exe'), AppLocation.installed);
    expect(at('/Users/me/Applications/$exe'), AppLocation.installed);
    expect(at('/Volumes/olbel Desk/$exe'), AppLocation.diskImage);
    expect(at('/private/var/folders/x/T/AppTranslocation/1/d/$exe'),
        AppLocation.translocated);
    expect(at('/Users/me/Downloads/$exe'), AppLocation.elsewhere);
    expect(AppLocation.installed.warning, isNull);
  });

  test('reads the state of launchd jobs', () {
    expect(launchctlSaysRunning(0, 'x = {\n\tstate = running\n}'), isTrue);
    expect(launchctlSaysRunning(0, '\tstate = not running\n'), isFalse);
    expect(launchctlSaysRunning(113, ''), isFalse);
  });

  test('warns only about connections that quitting ends', () {
    String w(String raw, {bool service = false}) =>
        ConnectionCounts.parse(raw).quitWarning(hasService: service);
    expect(w('{"outgoing":0,"incoming":0}'), '');
    expect(w('{"outgoing":0,"incoming":null}'), '');
    expect(w('garbage'), '');
    expect(w('{"outgoing":0,"incoming":1}'), contains('1 个正在连接本机'));
    expect(w('{"outgoing":0,"incoming":1}', service: true), '');
    expect(w('{"outgoing":2,"incoming":1}', service: true),
        allOf(contains('2 个正在进行'), isNot(contains('本机'))));
  });

  testWidgets('resets nothing without a choice and a confirmation, and only us',
      (tester) async {
    final calls = <List<String>>[];
    await tester.pumpWidget(MaterialApp(
        home: PermissionRepairDialog(const {MacPermission.accessibility},
            run: (exe, args) async {
      calls.add([exe, ...args]);
      return ProcessResult(0, 0, '', '');
    })));
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.text('辅助功能'));
    await tester.pump();
    await tester.tap(find.text('下一步'));
    await tester.pump();
    expect(calls, isEmpty);
    expect(find.textContaining('只影响 olbel Desk'), findsOneWidget);
    await tester.tap(find.text('确认清除'));
    await tester.pump();
    expect(calls, [
      ['/usr/bin/tccutil', 'reset', 'Accessibility', 'com.olbel.desk']
    ]);
    expect(find.textContaining('已清除：辅助功能'), findsOneWidget);
  });
}
