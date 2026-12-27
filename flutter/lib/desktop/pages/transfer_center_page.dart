import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/peer_model.dart' show formatLastConnected;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/transfer_history.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';

enum _TransferCategory {
  active('正在传输'),
  waiting('等待中'),
  paused('已暂停'),
  unfinished('等待恢复'),
  done('已完成'),
  failed('已失败');

  const _TransferCategory(this.label);
  final String label;
}

/// Unified File Transfer Center backed strictly by real live FileTransfer window IPC
/// and persisted `TransferHistory`. Never fabricates background progress.
class TransferCenterPage extends StatefulWidget {
  const TransferCenterPage({super.key});

  @override
  State<TransferCenterPage> createState() => _TransferCenterPageState();
}

class _TransferCenterPageState extends State<TransferCenterPage> {
  static const _rateLimitKey = 'olbel-transfer-rate-limit-kbps';
  static const _rateOptions = <(String label, int kbps)>[
    ('不限速', 0),
    ('1 MB/s', 1024),
    ('2 MB/s', 2048),
    ('5 MB/s', 5120),
    ('10 MB/s', 10240),
  ];

  _TransferCategory _tab = _TransferCategory.active;
  List<Map<String, dynamic>> _liveJobs = const [];
  List<TransferRecord> _history = const [];
  int _rateLimitKbps = 0;
  Timer? _pollTimer;
  int? _liveWindowId;

  @override
  void initState() {
    super.initState();
    _rateLimitKbps =
        int.tryParse(bind.mainGetLocalOption(key: _rateLimitKey).trim()) ?? 0;
    _refresh();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final live = <Map<String, dynamic>>[];
    int? activeWin;
    try {
      final winIds = await DesktopMultiWindow.getAllSubWindowIds();
      for (final wid in winIds) {
        try {
          final raw =
              await DesktopMultiWindow.invokeMethod(wid, kWindowEventFtGetJobs);
          if (raw is String && raw.isNotEmpty) {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              activeWin = wid;
              for (final item in decoded) {
                if (item is Map) live.add(Map<String, dynamic>.from(item));
              }
            }
          }
        } catch (_) {}
      }
    } catch (_) {}
    final hist = TransferHistory.load();
    if (!mounted) return;
    setState(() {
      _liveWindowId = activeWin;
      _liveJobs = live;
      _history = hist;
    });
  }

  Future<void> _jobAction(String peerId, int jobId, String action) async {
    final wid = _liveWindowId;
    if (wid == null) return;
    try {
      await DesktopMultiWindow.invokeMethod(
        wid,
        kWindowEventFtJobAction,
        jsonEncode({'peerId': peerId, 'jobId': jobId, 'action': action}),
      );
      await _refresh();
    } catch (e) {
      showToast('操作失败：$e');
    }
  }

  Future<void> _repeatRecord(TransferRecord r) async {
    if (!r.download) {
      final check = checkUploadSource(r);
      if (!check.exists) {
        showToast(check.message ?? '原文件已不存在或被移动，无法重新传输');
        return;
      }
      if (check.changed) {
        showToast(check.message ?? '原文件已修改，将按当前内容重新传输');
      }
    }
    // Try dispatching directly into an already-open file transfer tab first.
    final wid = _liveWindowId;
    if (wid != null) {
      try {
        final ok = await DesktopMultiWindow.invokeMethod(
          wid,
          kWindowEventFtRepeat,
          jsonEncode(r.toJson()),
        );
        if (ok == true) {
          await DesktopMultiWindow.invokeMethod(
              wid, kWindowEventActiveSession, r.peerId);
          showToast('已开始重新传输');
          await _refresh();
          return;
        }
      } catch (_) {}
    }
    await TransferHistory.request(r);
    if (!mounted) return;
    connect(context, r.peerId, isFileTransfer: true);
  }

  Future<void> _batchRetryFailed() async {
    final failed = _history
        .where((r) =>
            r.result == TransferResult.failed ||
            r.result == TransferResult.cancelled)
        .toList();
    if (failed.isEmpty) return;
    for (final r in failed) {
      if (!r.download && !checkUploadSource(r).exists) continue;
      await TransferHistory.request(r);
    }
    final firstPeer = failed.first.peerId;
    if (firstPeer.isNotEmpty && mounted) {
      connect(context, firstPeer, isFileTransfer: true);
      showToast('已排队 ${failed.length} 个重试任务');
    }
  }

  String _formatEta(num total, num finished, num speed) {
    if (speed <= 0 || total <= finished) return '计算中';
    final secs = ((total - finished) / speed).ceil();
    if (secs < 60) return '约 ${secs}s';
    final mins = secs ~/ 60;
    if (mins < 60) return '约 ${mins}m${secs % 60}s';
    return '约 ${mins ~/ 60}h${mins % 60}m';
  }

  List<Map<String, dynamic>> get _filteredLive => switch (_tab) {
        _TransferCategory.active =>
          _liveJobs.where((j) => j['state'] == 'inProgress').toList(),
        _TransferCategory.waiting =>
          _liveJobs.where((j) => j['state'] == 'queued').toList(),
        _TransferCategory.paused =>
          _liveJobs.where((j) => j['state'] == 'paused').toList(),
        _ => const [],
      };

  List<TransferRecord> get _filteredHistory => switch (_tab) {
        _TransferCategory.unfinished =>
          _history.where((r) => r.result == TransferResult.unfinished).toList(),
        _TransferCategory.done =>
          _history.where((r) => r.result == TransferResult.done).toList(),
        _TransferCategory.failed => _history
            .where((r) =>
                r.result == TransferResult.failed ||
                r.result == TransferResult.cancelled)
            .toList(),
        _ => const [],
      };

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final border = isDark ? const Color(0xFF2B313D) : MyTheme.line;
    final isLiveTab = _tab == _TransferCategory.active ||
        _tab == _TransferCategory.waiting ||
        _tab == _TransferCategory.paused;

    final liveItems = _filteredLive;
    final histItems = _filteredHistory;

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text('统一文件传输中心',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const Spacer(),
              Text('远控期间限速：', style: TextStyle(fontSize: 12, color: muted)),
              DropdownButton<int>(
                value: _rateOptions.any((e) => e.$2 == _rateLimitKbps)
                    ? _rateLimitKbps
                    : 0,
                isDense: true,
                underline: const SizedBox.shrink(),
                items: [
                  for (final (label, kbps) in _rateOptions)
                    DropdownMenuItem(value: kbps, child: Text(label)),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _rateLimitKbps = v);
                  bind.mainSetLocalOption(key: _rateLimitKey, value: '$v');
                  showToast(v == 0 ? '已关闭上传限速' : '上传限速已设为 ${v ~/ 1024} MB/s');
                },
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: '刷新列表',
                onPressed: _refresh,
                icon: const Icon(Icons.refresh_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final cat in _TransferCategory.values)
                ChoiceChip(
                  label: Text(cat.label),
                  selected: _tab == cat,
                  onSelected: (_) => setState(() => _tab = cat),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                _liveWindowId == null && isLiveTab
                    ? '当前没有打开的文件传输会话'
                    : '共 ${isLiveTab ? liveItems.length : histItems.length} 项',
                style: TextStyle(fontSize: 12, color: muted),
              ),
              const Spacer(),
              if (_tab == _TransferCategory.failed && histItems.isNotEmpty)
                TextButton.icon(
                  onPressed: _batchRetryFailed,
                  icon: const Icon(Icons.replay_rounded, size: 16),
                  label: const Text('批量重试失败'),
                ),
              if (_tab == _TransferCategory.done && histItems.isNotEmpty)
                TextButton.icon(
                  onPressed: () async {
                    await TransferHistory.clearCompleted();
                    await _refresh();
                  },
                  icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                  label: const Text('清理已完成记录'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(color: border),
                borderRadius: BorderRadius.circular(10),
              ),
              child: isLiveTab
                  ? (liveItems.isEmpty
                      ? Center(
                          child: Text(
                            '暂无${_tab.label}的真实任务',
                            style: TextStyle(color: muted, fontSize: 13),
                          ),
                        )
                      : ListView.separated(
                          itemCount: liveItems.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final j = liveItems[i];
                            final peerId = '${j['peerId'] ?? ''}';
                            final jobId = j['jobId'] is int ? j['jobId'] as int : -1;
                            final total = (j['totalSize'] as num?) ?? 0;
                            final finished = (j['finishedSize'] as num?) ?? 0;
                            final speed = (j['speed'] as num?) ?? 0;
                            final pct = ((j['percent'] as num?) ?? 0).toDouble();
                            final download = j['download'] == true;
                            final state = '${j['state'] ?? ''}';
                            final localPath = '${j['localPath'] ?? ''}';
                            return ListTile(
                              leading: Icon(download
                                  ? Icons.download_rounded
                                  : Icons.upload_rounded),
                              title: Text('${j['fileName'] ?? ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const SizedBox(height: 4),
                                  LinearProgressIndicator(value: pct),
                                  const SizedBox(height: 4),
                                  Text(
                                    [
                                      '设备 $peerId',
                                      '${readableFileSize(finished.toDouble())} / ${readableFileSize(total.toDouble())}',
                                      if (speed > 0)
                                        '${readableFileSize(speed.toDouble())}/s',
                                      if (state == 'inProgress')
                                        _formatEta(total, finished, speed),
                                    ].join(' · '),
                                    style:
                                        TextStyle(fontSize: 11.5, color: muted),
                                  ),
                                ],
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (state == 'inProgress')
                                    IconButton(
                                      tooltip: '暂停',
                                      icon: const Icon(Icons.pause_rounded,
                                          size: 18),
                                      onPressed: () =>
                                          _jobAction(peerId, jobId, 'pause'),
                                    ),
                                  if (state == 'paused')
                                    IconButton(
                                      tooltip: '继续',
                                      icon: const Icon(Icons.play_arrow_rounded,
                                          size: 18),
                                      onPressed: () =>
                                          _jobAction(peerId, jobId, 'resume'),
                                    ),
                                  IconButton(
                                    tooltip: '取消',
                                    icon: const Icon(Icons.close_rounded,
                                        size: 18),
                                    onPressed: () =>
                                        _jobAction(peerId, jobId, 'cancel'),
                                  ),
                                  IconButton(
                                    tooltip: '打开所在文件夹',
                                    icon: const Icon(Icons.folder_open_rounded,
                                        size: 18),
                                    onPressed: () async {
                                      if (!await revealLocalPath(localPath)) {
                                        showToast('文件已不在原来的位置');
                                      }
                                    },
                                  ),
                                ],
                              ),
                            );
                          },
                        ))
                  : (histItems.isEmpty
                      ? Center(
                          child: Text(
                            '暂无${_tab.label}的记录',
                            style: TextStyle(color: muted, fontSize: 13),
                          ),
                        )
                      : ListView.separated(
                          itemCount: histItems.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final r = histItems[i];
                            return ListTile(
                              leading: Icon(r.download
                                  ? Icons.download_rounded
                                  : Icons.upload_rounded),
                              title: Text(
                                r.download ? r.localPath : r.remotePath,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                [
                                  '设备 ${r.peerId}',
                                  if (r.size > 0)
                                    readableFileSize(r.size.toDouble()),
                                  formatLastConnected(
                                      r.time.millisecondsSinceEpoch ~/ 1000),
                                ].join(' · '),
                                style: TextStyle(fontSize: 11.5, color: muted),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (r.peerId.isNotEmpty)
                                    IconButton(
                                      tooltip:
                                          r.result == TransferResult.unfinished
                                              ? '打开会话恢复'
                                              : '重新传输',
                                      icon: const Icon(Icons.replay_rounded,
                                          size: 18),
                                      onPressed: () => _repeatRecord(r),
                                    ),
                                  IconButton(
                                    tooltip: '打开所在文件夹',
                                    icon: const Icon(Icons.folder_open_rounded,
                                        size: 18),
                                    onPressed: () async {
                                      if (!await revealLocalPath(r.localPath)) {
                                        showToast('文件已不在原来的位置');
                                      }
                                    },
                                  ),
                                ],
                              ),
                            );
                          },
                        )),
            ),
          ),
        ],
      ),
    );
  }
}
