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

  /// Whether hidden files/directories were included in the original job.
  /// Defaults to `false` for legacy records so repeating never widens file scope.
  final bool showHidden;

  /// Snapshot of local source file metadata at transfer time (for upload repeat validation).
  final int? sourceSize;
  final int? sourceMtimeMs;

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
    this.showHidden = false,
    this.sourceSize,
    this.sourceMtimeMs,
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
        'show_hidden': showHidden,
        if (sourceSize != null) 'source_size': sourceSize,
        if (sourceMtimeMs != null) 'source_mtime_ms': sourceMtimeMs,
        'result': result.name,
      };

  static TransferRecord? fromJson(Object? json) {
    try {
      final m = json as Map;
      final time = m['time'];
      final peer = m['peer'];
      final download = m['download'];
      final local = m['local'];
      final remote = m['remote'];
      final size = m['size'];
      final resultName = m['result'];
      if (time is! int ||
          peer is! String ||
          download is! bool ||
          local is! String ||
          remote is! String ||
          size is! int ||
          resultName is! String) {
        return null;
      }
      return TransferRecord(
        time: DateTime.fromMillisecondsSinceEpoch(time),
        peerId: peer,
        download: download,
        localPath: local,
        remotePath: remote,
        size: size,
        isDir: m['dir'] == true,
        remoteIsWindows: m['remote_windows'] == true,
        // Missing field in legacy history MUST default to false.
        showHidden: m['show_hidden'] == true,
        sourceSize: m['source_size'] is int ? m['source_size'] as int : null,
        sourceMtimeMs:
            m['source_mtime_ms'] is int ? m['source_mtime_ms'] as int : null,
        result: TransferResult.values.byName(resultName),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Result of checking a local source before repeating an upload.
class SourceCheckResult {
  final bool exists;
  final bool changed;
  final int? currentSize;
  final int? currentMtimeMs;
  final String? message;

  const SourceCheckResult({
    required this.exists,
    this.changed = false,
    this.currentSize,
    this.currentMtimeMs,
    this.message,
  });
}

SourceCheckResult checkUploadSource(TransferRecord r) {
  if (r.download) return const SourceCheckResult(exists: true);
  if (r.localPath.isEmpty) {
    return const SourceCheckResult(
      exists: false,
      message: '原文件路径为空，无法重新传输',
    );
  }
  final type = FileSystemEntity.typeSync(r.localPath, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    return const SourceCheckResult(
      exists: false,
      message: '原文件已不存在或被移动，无法重新传输',
    );
  }
  if (r.isDir || type == FileSystemEntityType.directory) {
    return const SourceCheckResult(exists: true);
  }
  try {
    final stat = FileStat.statSync(r.localPath);
    final sizeChanged = r.sourceSize != null && stat.size != r.sourceSize;
    final mtimeMs = stat.modified.millisecondsSinceEpoch;
    final mtimeChanged =
        r.sourceMtimeMs != null && mtimeMs != r.sourceMtimeMs;
    if (sizeChanged || mtimeChanged) {
      return SourceCheckResult(
        exists: true,
        changed: true,
        currentSize: stat.size,
        currentMtimeMs: mtimeMs,
        message: '原文件自上次传输后已修改，将按当前内容重新传输',
      );
    }
    return SourceCheckResult(
      exists: true,
      currentSize: stat.size,
      currentMtimeMs: mtimeMs,
    );
  } catch (_) {
    return const SourceCheckResult(exists: true);
  }
}

/// Captures `(size, mtimeMs)` for a local regular file, or `(null, null)` if unavailable.
(int?, int?) localFileSnapshot(String path) {
  if (path.isEmpty) return (null, null);
  try {
    final st = FileStat.statSync(path);
    if (st.type == FileSystemEntityType.file) {
      return (st.size, st.modified.millisecondsSinceEpoch);
    }
  } catch (_) {}
  return (null, null);
}

class _PendingTransferRequest {
  final String id;
  final String peerId;
  final String launchId;
  final int atMs;
  final TransferRecord record;

  const _PendingTransferRequest({
    required this.id,
    required this.peerId,
    required this.launchId,
    required this.atMs,
    required this.record,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'peer': peerId,
        'launch_id': launchId,
        'at_ms': atMs,
        'record': record.toJson(),
      };

  static _PendingTransferRequest? fromJson(Object? raw) {
    try {
      final m = raw as Map;
      final id = m['id'];
      final peer = m['peer'];
      final launchId = m['launch_id'];
      final atMs = m['at_ms'];
      final rec = TransferRecord.fromJson(m['record']);
      if (id is! String ||
          id.isEmpty ||
          peer is! String ||
          peer.isEmpty ||
          launchId is! String ||
          atMs is! int ||
          rec == null) {
        return null;
      }
      return _PendingTransferRequest(
        id: id,
        peerId: peer,
        launchId: launchId,
        atMs: atMs,
        record: rec,
      );
    } catch (_) {
      return null;
    }
  }
}

class TransferHistory {
  static const _key = 'olbel-transfer-history';
  static const _legacyRequestKey = 'olbel-transfer-request';
  static const _requestsKey = 'olbel-transfer-requests-v2';
  static const maxRecords = 200;
  static const requestMaxAgeMs = 120000;

  static int _reqSeq = 0;
  static final Set<String> _claimedIds = <String>{};
  static Future<void> _serial = Future<void>.value();

  /// Injectable storage/clock/launchId hooks for deterministic unit tests.
  static String Function(String key) _readOption =
      (k) => bind.mainGetLocalOption(key: k);
  static Future<void> Function(String key, String value) _writeOption =
      (k, v) => bind.mainSetLocalOption(key: k, value: v);
  static String Function() _readLaunchId = () {
    try {
      return bind.mainGetCommonSync(key: 'olbel-launch-id');
    } catch (_) {
      return '';
    }
  };
  static int Function() _nowMs = () => DateTime.now().millisecondsSinceEpoch;

  @visibleForTesting
  static void configureForTest({
    required String Function(String key) read,
    required Future<void> Function(String key, String value) write,
    required String Function() launchId,
    required int Function() nowMs,
  }) {
    _readOption = read;
    _writeOption = write;
    _readLaunchId = launchId;
    _nowMs = nowMs;
    _claimedIds.clear();
    _serial = Future<void>.value();
    _reqSeq = 0;
  }

  @visibleForTesting
  static void resetTestConfig() {
    _readOption = (k) => bind.mainGetLocalOption(key: k);
    _writeOption = (k, v) => bind.mainSetLocalOption(key: k, value: v);
    _readLaunchId = () {
      try {
        return bind.mainGetCommonSync(key: 'olbel-launch-id');
      } catch (_) {
        return '';
      }
    };
    _nowMs = () => DateTime.now().millisecondsSinceEpoch;
    _claimedIds.clear();
    _serial = Future<void>.value();
  }

  static Future<T> _enqueue<T>(Future<T> Function() action) {
    final next = _serial.then((_) => action());
    _serial = next.then((_) {}, onError: (_) {});
    return next;
  }

  static List<TransferRecord> parse(String raw) {
    if (raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return [
        for (final item in decoded)
          if (TransferRecord.fromJson(item) case final r?) r
      ];
    } catch (e) {
      debugPrint('Transfer history: ${e.runtimeType}');
      return [];
    }
  }

  static List<TransferRecord> load() => parse(_readOption(_key));

  /// Newest first.
  static List<TransferRecord> add(
          List<TransferRecord> records, TransferRecord r) =>
      [r, ...records].take(maxRecords).toList();

  /// Serialized read-modify-write so concurrent record() calls never drop updates.
  static Future<void> record(TransferRecord r) => _enqueue(() async {
        final next = add(load(), r);
        await _writeOption(_key, jsonEncode(next.map((e) => e.toJson()).toList()));
      });

  /// Removes completed records (keeps unfinished/failed/cancelled/skipped).
  static Future<void> clearCompleted() => _enqueue(() async {
        final kept = load().where((r) => r.result != TransferResult.done).toList();
        await _writeOption(_key, jsonEncode(kept.map((e) => e.toJson()).toList()));
      });

  static List<_PendingTransferRequest> _loadRawRequests() {
    final raw = _readOption(_requestsKey);
    if (raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return [
        for (final item in decoded)
          if (_PendingTransferRequest.fromJson(item) case final req?) req
      ];
    } catch (e) {
      debugPrint('Transfer request queue damaged: ${e.runtimeType}');
      return [];
    }
  }

  static bool _isFresh(_PendingTransferRequest req, String launchId, int nowMs) {
    if (launchId.isNotEmpty && req.launchId != launchId) return false;
    final age = nowMs - req.atMs;
    // Reject both expired requests and clock rollbacks (age < 0).
    return age >= 0 && age <= requestMaxAgeMs;
  }

  /// Queues a repeat transfer request isolated by (peerId, requestId).
  /// Multiple requests for the same or different peers never overwrite each other.
  static Future<String> request(TransferRecord r) => _enqueue(() async {
        final nowMs = _nowMs();
        final launchId = _readLaunchId();
        final reqId = '${nowMs}_${++_reqSeq}_${r.peerId}';
        final kept = _loadRawRequests()
            .where((req) => _isFresh(req, launchId, nowMs))
            .toList();
        kept.add(_PendingTransferRequest(
          id: reqId,
          peerId: r.peerId,
          launchId: launchId,
          atMs: nowMs,
          record: r,
        ));
        // Clear legacy single-slot key if present.
        if (_readOption(_legacyRequestKey).isNotEmpty) {
          await _writeOption(_legacyRequestKey, '');
        }
        await _writeOption(
            _requestsKey, jsonEncode(kept.map((e) => e.toJson()).toList()));
        return reqId;
      });

  /// Atomically claims and removes all fresh pending requests for [peerId].
  /// Safe against corrupt JSON, clock rollback, restarts, and duplicate window consumption.
  static Future<List<TransferRecord>> takeRequestsForPeer(String peerId) =>
      _enqueue(() async {
        final nowMs = _nowMs();
        final launchId = _readLaunchId();
        if (_readOption(_legacyRequestKey).isNotEmpty) {
          await _writeOption(_legacyRequestKey, '');
        }
        final raw = _readOption(_requestsKey);
        if (raw.isEmpty) return const [];
        final parsed = _loadRawRequests();
        final matched = <TransferRecord>[];
        final remaining = <_PendingTransferRequest>[];
        var changed = parsed.isEmpty;
        for (final req in parsed) {
          if (!_isFresh(req, launchId, nowMs)) {
            changed = true;
            continue;
          }
          if (req.peerId == peerId) {
            changed = true;
            if (_claimedIds.add(req.id)) {
              matched.add(req.record);
            }
          } else {
            remaining.add(req);
          }
        }
        if (changed) {
          await _writeOption(
            _requestsKey,
            remaining.isEmpty
                ? ''
                : jsonEncode(remaining.map((e) => e.toJson()).toList()),
          );
        }
        return matched;
      });

  /// Backward-compatible single-item helper for callers/tests.
  static Future<TransferRecord?> takeRequest(String peerId) async {
    final list = await takeRequestsForPeer(peerId);
    return list.isEmpty ? null : list.first;
  }

  /// Drops any pending requests matching [peerId] (or all when null).
  static Future<void> clearPendingRequests([String? peerId]) => _enqueue(() async {
        if (peerId == null) {
          await _writeOption(_requestsKey, '');
          await _writeOption(_legacyRequestKey, '');
          return;
        }
        final remaining =
            _loadRawRequests().where((req) => req.peerId != peerId).toList();
        await _writeOption(
          _requestsKey,
          remaining.isEmpty
              ? ''
              : jsonEncode(remaining.map((e) => e.toJson()).toList()),
        );
      });

  static Future<void> clear() => _enqueue(() => _writeOption(_key, ''));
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
