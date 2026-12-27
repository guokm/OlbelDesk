import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common/error_translator.dart';
import 'package:flutter_hbb/models/platform_model.dart';

enum ConnectionOutcome { connected, failed, cancelled }

/// Local record of a remote connection session.
/// Strictly allow-listed fields: NEVER stores passwords, tokens, clipboard, or screenshots.
class ConnectionRecord {
  final String peerId;
  final String alias;
  final int startedAtMs;
  final int endedAtMs;
  final int durationSec;
  final ConnectionOutcome result;
  final String disconnectReason;

  const ConnectionRecord({
    required this.peerId,
    this.alias = '',
    required this.startedAtMs,
    required this.endedAtMs,
    required this.durationSec,
    required this.result,
    this.disconnectReason = '',
  });

  Map<String, dynamic> toJson() => {
        'peer_id': peerId,
        if (alias.isNotEmpty) 'alias': alias,
        'started_at_ms': startedAtMs,
        'ended_at_ms': endedAtMs,
        'duration_sec': durationSec,
        'result': result.name,
        if (disconnectReason.isNotEmpty) 'reason': disconnectReason,
      };

  static ConnectionRecord? fromJson(Object? raw) {
    try {
      final m = raw as Map;
      final peerId = m['peer_id'];
      final startedAtMs = m['started_at_ms'];
      final endedAtMs = m['ended_at_ms'];
      final durationSec = m['duration_sec'];
      final resultName = m['result'];
      if (peerId is! String ||
          peerId.isEmpty ||
          startedAtMs is! int ||
          endedAtMs is! int ||
          durationSec is! int ||
          resultName is! String) {
        return null;
      }
      return ConnectionRecord(
        peerId: peerId,
        alias: m['alias'] is String ? m['alias'] as String : '',
        startedAtMs: startedAtMs,
        endedAtMs: endedAtMs,
        durationSec: durationSec < 0 ? 0 : durationSec,
        result: ConnectionOutcome.values.byName(resultName),
        disconnectReason: m['reason'] is String ? m['reason'] as String : '',
      );
    } catch (_) {
      return null;
    }
  }
}

class ConnectionHistory {
  static const _key = 'olbel-connection-history';
  static const _enabledKey = 'olbel-connection-history-enabled';
  static const maxRecords = 200;

  static Future<void> _serial = Future<void>.value();
  static String Function(String key) _read =
      (k) => bind.mainGetLocalOption(key: k);
  static Future<void> Function(String key, String value) _write =
      (k, v) => bind.mainSetLocalOption(key: k, value: v);

  @visibleForTesting
  static void configureForTest({
    required String Function(String key) read,
    required Future<void> Function(String key, String value) write,
  }) {
    _read = read;
    _write = write;
    _serial = Future<void>.value();
  }

  @visibleForTesting
  static void resetTestConfig() {
    _read = (k) => bind.mainGetLocalOption(key: k);
    _write = (k, v) => bind.mainSetLocalOption(key: k, value: v);
    _serial = Future<void>.value();
  }

  static Future<T> _enqueue<T>(Future<T> Function() fn) {
    final next = _serial.then((_) => fn());
    _serial = next.then((_) {}, onError: (_) {});
    return next;
  }

  static bool get enabled => _read(_enabledKey) != 'N';

  static Future<void> setEnabled(bool value) =>
      _enqueue(() => _write(_enabledKey, value ? 'Y' : 'N'));

  static List<ConnectionRecord> load() {
    final raw = _read(_key);
    if (raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (ConnectionRecord.fromJson(item) case final r?) r
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<void> record(ConnectionRecord entry) {
    if (!enabled) return Future.value();
    final rawReason = entry.disconnectReason.isEmpty
        ? ''
        : ErrorTranslator.redact(entry.disconnectReason, peerId: entry.peerId);
    final safeReason = rawReason.replaceAll(
        RegExp(r'(password|token|secret|key)\s*=\s*\S+', caseSensitive: false),
        '[已脱敏]');
    final sanitized = ConnectionRecord(
      peerId: entry.peerId,
      alias: entry.alias,
      startedAtMs: entry.startedAtMs,
      endedAtMs: entry.endedAtMs,
      durationSec: entry.durationSec < 0 ? 0 : entry.durationSec,
      result: entry.result,
      disconnectReason: safeReason,
    );
    return _enqueue(() async {
      final next = [sanitized, ...load()].take(maxRecords).toList();
      await _write(_key, jsonEncode(next.map((e) => e.toJson()).toList()));
    });
  }

  static Future<void> clear() => _enqueue(() => _write(_key, ''));
}
