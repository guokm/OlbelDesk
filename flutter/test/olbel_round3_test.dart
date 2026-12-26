import 'dart:convert';

import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/device_book.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('normalize pasted numeric IDs without damaging host names', () {
    expect(trimID(' 123–456-789 '), '123456789');
    expect(trimID('home-pc.example.com'), 'home-pc.example.com');
  });

  test('show individual display frame rates and clear missing samples', () {
    final data = QualityMonitorData()..fps = ' 30  25 ';
    expect(data.fpsLabel, '#1  30 fps   #2  25 fps');
    data.fps = '';
    expect(data.fpsLabel, isEmpty);
  });

  Map<String, DeviceEntry> entries(Map<String, String> groups) =>
      {for (final e in groups.entries) e.key: DeviceEntry(group: e.value)};

  test('device export only includes IDs, names, groups and pins', () {
    final raw = exportDevices({
      '123': const DeviceEntry(group: '办公', name: '电脑', pinned: true),
      'home-pc': const DeviceEntry()
    });
    final list = jsonDecode(raw)['devices'] as List;
    expect(list[0].keys, unorderedEquals(['id', 'group', 'name', 'pinned']));
    expect(list[1].keys, unorderedEquals(['id', 'group']));
    final back = parseDevices(raw);
    expect((back['123']!.group, back['123']!.name, back['123']!.pinned),
        ('办公', '电脑', true));
  });

  test('reads lists exported by the previous version', () {
    expect(
        parseDevices(
                '{"format":"olbel-devices-v1","devices":[{"id":"1","group":"a"}]}')['1']!
            .group,
        'a');
  });

  test('reject malformed, duplicate and unsafe imports', () {
    for (final raw in [
      '{}',
      'x',
      '{"format":"olbel-devices-v1","devices":[{"id":"1","group":""},{"id":"1","group":""}]}',
      '{"format":"olbel-devices-v1","devices":[{"id":"1","group":"","name":5}]}',
      exportDevices(entries({'x?password=secret': ''})),
      exportDevices(entries({'123': 'x' * 41}))
    ]) {
      expect(() => parseDevices(raw), throwsFormatException);
    }
  });

  test('imports fill gaps and ask only about real differences', () {
    const local = {
      'a': DeviceEntry(group: '办公', name: '甲', pinned: true),
      'b': DeviceEntry(),
      'c': DeviceEntry(group: '家')
    };
    const file = {
      'a': DeviceEntry(group: '外地', name: '甲'),
      'b': DeviceEntry(group: '外地', name: '乙'),
      'c': DeviceEntry(),
      'd': DeviceEntry(group: '新')
    };
    expect(importConflicts(local, file), {'a'});
    final kept = mergeDevices(local, file, ImportConflict.keepLocal);
    expect([for (final d in kept.values) d.group], ['办公', '外地', '家', '新']);
    expect(kept['a']!.pinned, isTrue);
    expect(kept['b']!.name, '乙');
    final replaced = mergeDevices(local, file, ImportConflict.useFile);
    expect([for (final d in replaced.values) d.group], ['外地', '外地', '家', '新']);
  });

  test('groups and pins survive a restart, renames merge, deletes keep devices',
      () async {
    final disk = <String, String>{};
    DeviceBook open() =>
        DeviceBook((k) => disk[k] ?? '', (k, v) async => disk[k] = v);
    final book = open();
    await book.assign(['1', '2'], '甲');
    await book.assign(['3'], '乙');
    await book.setPinned('3', true);
    expect(open().groups, {'1': '甲', '2': '甲', '3': '乙'});
    expect(open().pins, {'3'});
    await book.save(groups: renameGroup(book.groups, '甲', '乙'));
    expect(book.names, ['乙']);
    await book.save(groups: deleteGroup(book.groups, '乙'));
    expect(open().groups, isEmpty);
    await book.setPinned('3', false);
    expect(open().pins, isEmpty);
    expect(book.revision.value, '6');
    disk.updateAll((_, __) => '[broken');
    expect(open().groups, isEmpty);
  });
}
