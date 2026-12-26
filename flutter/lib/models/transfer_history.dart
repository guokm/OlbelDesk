import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/platform_model.dart';

enum TransferResult { done, skipped, cancelled, failed, unfinished }

/// One finished transfer. Kept on this computer only.
class TransferRecord {
  final DateTime time;
  final String peerId;
  final bool download;
  final String localPath;
  final String remotePath;
  final int size;
  final bool isDir;

  /// Of the target of an upload.
  final bool remoteIsWindows;
  final TransferResult result;

  const TransferRecord({
    required this.time,
    required this.peerId,
    required this.download,
    required this.localPath,
    required this.remotePath,
    required this.size,
    this.isDir = false,
    this.remoteIsWindows = false,
    required this.result,
  });

  Map<String, dynamic> toJson() => {
        'time': time.millisecondsSinceEpoch,
        'peer': peerId,
        'download': download,
        'local': localPath,
        'remote': remotePath,
        'size': size,
        'dir': isDir,
        'remote_windows': remoteIsWindows,
        'result': result.name,
      };

  static TransferRecord? fromJson(Object? json) {
    try {
      final m = json as Map;
      return TransferRecord(
        time: DateTime.fromMillisecondsSinceEpoch(m['time']),
        peerId: m['peer'],
        download: m['download'],
        localPath: m['local'],
        remotePath: m['remote'],
        size: m['size'],
        isDir: m['dir'] == true,
        remoteIsWindows: m['remote_windows'] == true,
        result: TransferResult.values.byName(m['result']),
      );
    } catch (_) {
      return null;
    }
  }
}

class TransferHistory {
  static const _key = 'olbel-transfer-history';
  static const maxRecords = 200;

  static List<TransferRecord> parse(String raw) {
    if (raw.isEmpty) return [];
    try {
      return [
        for (final item in jsonDecode(raw) as List)
          if (TransferRecord.fromJson(item) case final r?) r
      ];
    } catch (e) {
      debugPrint('Transfer history: ${e.runtimeType}');
      return [];
    }
  }

  static List<TransferRecord> load() =>
      parse(bind.mainGetLocalOption(key: _key));

  /// Newest first.
  static List<TransferRecord> add(
          List<TransferRecord> records, TransferRecord r) =>
      [r, ...records].take(maxRecords).toList();

  /// Async all through: a failure must never reach the transfer it is about.
  static Future<void> record(TransferRecord r) async => await bind
      .mainSetLocalOption(key: _key, value: jsonEncode(add(load(), r)));

  static const _requestKey = 'olbel-transfer-request';

  /// Leaves [r] for the file transfer window of its peer, which is about to open.
  static Future<void> request(TransferRecord r) => bind.mainSetLocalOption(
      key: _requestKey,
      value: jsonEncode({
        ...r.toJson(),
        'requested': DateTime.now().millisecondsSinceEpoch
      }));

  /// The request for [peerId], once. One that was never picked up is not to surprise anybody later.
  static TransferRecord? takeRequest(String peerId) {
    final raw = bind.mainGetLocalOption(key: _requestKey);
    if (raw.isEmpty) return null;
    final json = jsonDecode(raw);
    final age = DateTime.now().millisecondsSinceEpoch - json['requested'];
    final r = TransferRecord.fromJson(json);
    if (r == null || r.peerId != peerId && age < 120000) return null;
    bind.mainSetLocalOption(key: _requestKey, value: '');
    return r.peerId == peerId && age < 120000 ? r : null;
  }

  static Future<void> clear() =>
      bind.mainSetLocalOption(key: _key, value: '');
}

/// The command that shows [path] in the system's file manager.
(String, List<String>) revealCommand(String path, String os) => switch (os) {
      'macos' => ('/usr/bin/open', ['-R', path]),
      'windows' => ('explorer.exe', ['/select,$path']),
      _ => ('xdg-open', [File(path).parent.path]),
    };

/// Shows a local file or folder in the system's file manager. False when it is gone.
Future<bool> revealLocalPath(String path) async {
  if (path.isEmpty ||
      FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) {
    return false;
  }
  final (exe, args) = revealCommand(path, Platform.operatingSystem);
  await Process.run(exe, args);
  return true;
}

enum ConflictPolicy {
  ask('每次询问'),
  overwrite('覆盖'),
  skip('跳过'),
  rename('自动重命名');

  const ConflictPolicy(this.label);
  final String label;

  static const _key = 'olbel-transfer-conflict';
  static ConflictPolicy load() {
    final raw = bind.mainGetLocalOption(key: _key);
    return values.firstWhere((p) => p.name == raw, orElse: () => ask);
  }

  Future<void> save() => bind.mainSetLocalOption(key: _key, value: name);
}

/// [name], or `name (1).ext` and so on when it is [taken]. File systems of Windows and macOS do
/// not tell upper from lower case.
String uniqueName(String name, Iterable<String> taken, {bool isDir = false}) {
  final used = {for (final t in taken) t.toLowerCase()};
  if (!used.contains(name.toLowerCase())) return name;
  final dot = isDir ? -1 : name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var i = 1;; i++) {
    final candidate = '$stem ($i)$ext';
    if (!used.contains(candidate.toLowerCase())) return candidate;
  }
}
