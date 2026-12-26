import 'package:flutter/material.dart';

enum CloseTransfers { background, keep, cancel }

/// Closing a window with transfers that are not finished. Returns null to leave it open.
class CloseTransfersDialog extends StatelessWidget {
  final int count;

  /// Whether they can really go on without the window.
  final bool background;
  const CloseTransfersDialog(
      {super.key, required this.count, required this.background});

  @override
  Widget build(BuildContext context) {
    void pick(CloseTransfers? c) => Navigator.pop(context, c);
    Widget option(
            CloseTransfers c, IconData icon, String title, String detail) =>
        ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(detail, style: const TextStyle(fontSize: 12)),
          onTap: () => pick(c),
        );
    return AlertDialog(
      title: Text('还有 $count 个传输没有完成', style: const TextStyle(fontSize: 17)),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (background)
            option(CloseTransfers.background, Icons.move_down_rounded,
                '后台继续传输', '隐藏窗口，传完后自动关闭。再次打开文件传输可以看到进度；退出 olbel Desk 会中断。'),
          option(CloseTransfers.keep, Icons.pause_circle_outline_rounded,
              '暂停并保留任务', '断开连接，已传输的部分保留。下次打开这台设备的文件传输时，可以选择继续。'),
          option(CloseTransfers.cancel, Icons.cancel_outlined, '取消传输',
              '停止并删除未传完的部分。'),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => pick(null), child: const Text('不关闭')),
      ],
    );
  }
}
