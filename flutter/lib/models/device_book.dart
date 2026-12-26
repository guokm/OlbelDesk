import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

/// Groups and pins of saved devices. Local to this computer.
class DeviceBook {
  static const maxGroupLength = 40;
  static const _groupKey = 'olbel-local-device-groups';
  static const _pinKey = 'olbel-local-device-pins';

  final String Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  /// Device id to group name, for devices that are in one.
  Map<String, String> groups = {};
  Set<String> pins = {};

  /// Changes with every edit, for widgets to listen to.
  final RxString revision = '0'.obs;

  DeviceBook(this._read, this._write) {
    try {
      final raw = _read(_groupKey);
      if (raw.isNotEmpty) groups = Map<String, String>.from(jsonDecode(raw));
    } catch (e) {
      debugPrint('Cannot read device groups: ${e.runtimeType}');
    }
    try {
      final raw = _read(_pinKey);
      if (raw.isNotEmpty) pins = Set<String>.from(jsonDecode(raw));
    } catch (e) {
      debugPrint('Cannot read device pins: ${e.runtimeType}');
    }
  }

  static DeviceBook? _instance;
  static DeviceBook get instance => _instance ??= DeviceBook(
      (k) => bind.getLocalFlutterOption(k: k),
      (k, v) => bind.setLocalFlutterOption(k: k, v: v));

  List<String> get names =>
      groups.values.where((n) => n.isNotEmpty).toSet().toList()..sort();

  String groupOf(String id) => groups[id] ?? '';
  bool isPinned(String id) => pins.contains(id);

  Future<void> save(
      {Map<String, String>? groups, Set<String>? pins}) async {
    if (groups != null) {
      this.groups = {
        for (final e in groups.entries)
          if (e.value.trim().isNotEmpty) e.key: e.value.trim()
      };
    }
    if (pins != null) this.pins = Set.of(pins);
    revision.value = '${int.parse(revision.value) + 1}';
    if (groups != null) await _write(_groupKey, jsonEncode(this.groups));
    if (pins != null) await _write(_pinKey, jsonEncode(this.pins.toList()));
  }

  /// An empty [group] takes the devices out of theirs.
  Future<void> assign(Iterable<String> ids, String group) =>
      save(groups: {...groups, for (final id in ids) id: group});

  Future<void> setPinned(String id, bool pinned) =>
      save(pins: pinned ? {...pins, id} : ({...pins}..remove(id)));

  /// Pinned devices first, otherwise unchanged.
  List<Peer> pinnedFirst(List<Peer> peers) => [
        ...peers.where((p) => pins.contains(p.id)),
        ...peers.where((p) => !pins.contains(p.id)),
      ];
}

/// Renaming to an existing name merges the two groups.
Map<String, String> renameGroup(
        Map<String, String> groups, String from, String to) =>
    {
      for (final e in groups.entries) e.key: e.value == from ? to : e.value
    };

/// The devices stay, without a group.
Map<String, String> deleteGroup(Map<String, String> groups, String name) =>
    {
      for (final e in groups.entries)
        if (e.value != name) e.key: e.value
    };

class DeviceEntry {
  final String name;
  final String group;
  final bool pinned;
  const DeviceEntry({this.name = '', this.group = '', this.pinned = false});
}

enum ImportConflict { keepLocal, useFile }

/// Reads a list written by [exportDevices]. Throws a [FormatException] rather than guessing.
Map<String, DeviceEntry> parseDevices(String raw) {
  final Object? data;
  try {
    data = jsonDecode(raw);
  } on FormatException {
    throw const FormatException('not JSON');
  }
  if (data is! Map ||
      data['format'] != 'olbel-devices-v1' ||
      data['devices'] is! List ||
      data['devices'].length > 5000) {
    throw const FormatException('not a device list');
  }
  final result = <String, DeviceEntry>{};
  for (final item in data['devices']) {
    if (item is! Map || item['id'] is! String || item['group'] is! String) {
      throw const FormatException('bad device');
    }
    final name = item['name'] ?? '', pinned = item['pinned'] ?? false;
    if (name is! String || name.length > 100 || pinned is! bool) {
      throw const FormatException('bad device');
    }
    final id = item['id'] as String;
    final group = (item['group'] as String).trim();
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$').hasMatch(id) ||
        group.length > DeviceBook.maxGroupLength ||
        result.containsKey(id)) {
      throw const FormatException('bad device');
    }
    result[id] = DeviceEntry(name: name.trim(), group: group, pinned: pinned);
  }
  return result;
}

/// Written field by field: passwords, tokens, keys and notes have no way in.
String exportDevices(Map<String, DeviceEntry> devices) =>
    const JsonEncoder.withIndent('  ').convert({
      'format': 'olbel-devices-v1',
      'devices': [
        for (final MapEntry(key: id, value: d) in devices.entries)
          {
            'id': id,
            'group': d.group,
            if (d.name.isNotEmpty) 'name': d.name,
            if (d.pinned) 'pinned': true,
          }
      ],
    });

/// Devices both sides know, with a different name or group.
Set<String> importConflicts(
        Map<String, DeviceEntry> local, Map<String, DeviceEntry> file) =>
    {
      for (final MapEntry(key: id, value: f) in file.entries)
        if (local[id] case final l?)
          if ((f.group.isNotEmpty && l.group.isNotEmpty && f.group != l.group) ||
              (f.name.isNotEmpty && l.name.isNotEmpty && f.name != l.name))
            id
    };

/// Fills gaps from the file. Where both have a value, [conflict] decides.
Map<String, DeviceEntry> mergeDevices(Map<String, DeviceEntry> local,
    Map<String, DeviceEntry> file, ImportConflict conflict) {
  String pick(String l, String f) => f.isEmpty
      ? l
      : l.isEmpty || conflict == ImportConflict.useFile
          ? f
          : l;
  return {
    ...local,
    for (final MapEntry(key: id, value: f) in file.entries)
      id: DeviceEntry(
        name: pick(local[id]?.name ?? '', f.name),
        group: pick(local[id]?.group ?? '', f.group),
        pinned: f.pinned || (local[id]?.pinned ?? false),
      )
  };
}
