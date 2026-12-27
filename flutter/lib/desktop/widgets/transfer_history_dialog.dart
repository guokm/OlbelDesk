import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/peer_model.dart' show formatLastConnected;
import 'package:flutter_hbb/models/transfer_history.dart';

Future<void> showTransferHistory(BuildContext context) => showDialog<void>(
    context: context, builder: (_) => const TransferHistoryDialog());

class TransferHistoryDialog extends StatefulWidget {
  /// For tests. The stored history otherwise.
  final List<TransferRecord>? records;
  const TransferHistoryDialog({super.key, this.records});

  @override
  State<TransferHistoryDialog> createState() => _TransferHistoryDialogState();
}

class _TransferHistoryDialogState extends State<TransferHistoryDialog> {
  late List<TransferRecord> records = widget.records ?? TransferHistory.load();

  Future<void> _again(TransferRecord r) async {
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
    // Unfinished jobs are kept by the peer's settings and appear there as paused.
    if (r.result != TransferResult.unfinished) {
      await TransferHistory.request(r);
    }
    if (!mounted) return;
    connect(context, r.peerId, isFileTransfer: true);
    Navigator.pop(context);
  }

  static String resultText(TransferResult r) => switch (r) {
        TransferResult.done => '已完成',
        TransferResult.skipped => '已跳过',
        TransferResult.cancelled => '已取消',
        TransferResult.unfinished => '未完成',
        TransferResult.failed => '失败',
      };

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('传输历史', style: TextStyle(fontSize: 17)),
        content: SizedBox(
          width: 560,
          height: 380,
          child: records.isEmpty
              ? const Center(child: Text('还没有传输记录'))
              : ListView.separated(
                  itemCount: records.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final r = records[i];
                    return ListTile(
                      dense: true,
                      leading: Icon(
                          r.download
                              ? Icons.download_rounded
                              : Icons.upload_rounded,
                          size: 20),
                      title: Text(r.download ? r.localPath : r.remotePath,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text([
                        resultText(r.result),
                        if (r.size > 0) readableFileSize(r.size.toDouble()),
                        '${r.download ? '来自' : '发往'} ${r.peerId}',
                        formatLastConnected(
                            r.time.millisecondsSinceEpoch ~/ 1000),
                      ].join(' · ')),
                      trailing:
                          Row(mainAxisSize: MainAxisSize.min, children: [
                        if (r.peerId.isNotEmpty)
                          IconButton(
                            tooltip: r.result == TransferResult.unfinished
                                ? '打开传输窗口，继续未完成的任务'
                                : '重新传输',
                            icon: const Icon(Icons.replay_rounded, size: 18),
                            onPressed: () => _again(r),
                          ),
                        IconButton(
                          tooltip: '在本机文件夹中显示',
                          icon: const Icon(Icons.folder_open_rounded, size: 18),
                          onPressed: () async {
                            if (!await revealLocalPath(r.localPath)) {
                              showToast('文件已不在原来的位置');
                            }
                          },
                        ),
                      ]),
                    );
                  }),
        ),
        actions: [
          TextButton(
              onPressed: records.isEmpty
                  ? null
                  : () async {
                      await TransferHistory.clear();
                      if (mounted) setState(() => records = []);
                    },
              child: const Text('清空记录')),
          FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭')),
        ],
      );
}
