import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Non-sensitive record of a remote desktop session that was open before an unexpected exit.
/// Strictly stores only peerId, display alias, and timestamp — NEVER passwords or tokens.
class RecoverableSession {
  final String peerId;
  final String alias;
  final int updatedAtMs;

  const RecoverableSession({
    required this.peerId,
    this.alias = '',
    required this.updatedAtMs,
  });

  Map<String, dynamic> toJson() => {
        'peer_id': peerId,
        if (alias.isNotEmpty) 'alias': alias,
        'updated_at_ms': updatedAtMs,
      };

  static RecoverableSession? fromJson(Object? raw) {
    try {
      final m = raw as Map;
      final peerId = m['peer_id'];
      final updatedAtMs = m['updated_at_ms'];
      if (peerId is! String || peerId.isEmpty || updatedAtMs is! int) {
        return null;
      }
      final alias = m['alias'] is String ? m['alias'] as String : '';
      return RecoverableSession(
        peerId: peerId,
        alias: alias,
        updatedAtMs: updatedAtMs,
      );
    } catch (_) {
      return null;
    }
  }
}

class SessionRecovery {
  static const _key = 'olbel-active-remote-sessions';
  static const maxSessions = 16;

  static Future<void> _serial = Future<void>.value();
  static String Function(String key) _read =
      (k) => bind.mainGetLocalOption(key: k);
  static Future<void> Function(String key, String value) _write =
      (k, v) => bind.mainSetLocalOption(key: k, value: v);
  static int Function() _nowMs = () => DateTime.now().millisecondsSinceEpoch;

  @visibleForTesting
  static void configureForTest({
    required String Function(String key) read,
    required Future<void> Function(String key, String value) write,
    int Function()? nowMs,
  }) {
    _read = read;
    _write = write;
    _nowMs = nowMs ?? () => DateTime.now().millisecondsSinceEpoch;
    _serial = Future<void>.value();
  }

  @visibleForTesting
  static void resetTestConfig() {
    _read = (k) => bind.mainGetLocalOption(key: k);
    _write = (k, v) => bind.mainSetLocalOption(key: k, value: v);
    _nowMs = () => DateTime.now().millisecondsSinceEpoch;
    _serial = Future<void>.value();
  }

  static Future<T> _enqueue<T>(Future<T> Function() fn) {
    final next = _serial.then((_) => fn());
    _serial = next.then((_) {}, onError: (_) {});
    return next;
  }

  static List<RecoverableSession> load() {
    final raw = _read(_key);
    if (raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (RecoverableSession.fromJson(item) case final s?) s
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<void> markActive(String peerId, {String alias = ''}) {
    if (peerId.isEmpty) return Future.value();
    return _enqueue(() async {
      final kept = load().where((s) => s.peerId != peerId).toList();
      kept.insert(
        0,
        RecoverableSession(
          peerId: peerId,
          alias: alias,
          updatedAtMs: _nowMs(),
        ),
      );
      final trimmed = kept.take(maxSessions).toList();
      await _write(
          _key, jsonEncode(trimmed.map((s) => s.toJson()).toList()));
    });
  }

  static Future<void> markClosed(String peerId) => _enqueue(() async {
        final remaining = load().where((s) => s.peerId != peerId).toList();
        await _write(
          _key,
          remaining.isEmpty
              ? ''
              : jsonEncode(remaining.map((s) => s.toJson()).toList()),
        );
      });

  static Future<void> clearAll() => _enqueue(() => _write(_key, ''));
}
