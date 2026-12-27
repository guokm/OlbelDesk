import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/models/device_book.dart';
import 'package:flutter_hbb/models/peer_model.dart';

Future<void> showQuickConnectDialog(
  BuildContext context, {
  required List<Peer> peers,
  Set<String> activePeerIds = const {},
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _QuickConnectDialog(
      peers: peers,
      activePeerIds: activePeerIds,
    ),
  );
}

class _QuickConnectDialog extends StatefulWidget {
  final List<Peer> peers;
  final Set<String> activePeerIds;

  const _QuickConnectDialog({
    required this.peers,
    required this.activePeerIds,
  });

  @override
  State<_QuickConnectDialog> createState() => _QuickConnectDialogState();
}

class _QuickConnectDialogState extends State<_QuickConnectDialog> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  List<Peer> get _filtered {
    final q = _controller.text.trim().toLowerCase();
    final book = DeviceBook.instance;
    final base = book.pinnedFirst(widget.peers);
    if (q.isEmpty) return base;
    final compactQ = q.replaceAll(' ', '').replaceAll('-', '');
    return base.where((p) {
      final group = book.groupOf(p.id).toLowerCase();
      return p.id.replaceAll(' ', '').toLowerCase().contains(compactQ) ||
          p.alias.toLowerCase().contains(q) ||
          p.hostname.toLowerCase().contains(q) ||
          p.username.toLowerCase().contains(q) ||
          group.contains(q);
    }).toList();
  }

  void _launch(Peer peer, {bool fileTransfer = false}) {
    Navigator.pop(context);
    connect(context, peer.id, isFileTransfer: fileTransfer);
  }

  void _submit() {
    final list = _filtered;
    if (list.isNotEmpty) {
      _launch(list[_selected.clamp(0, list.length - 1)]);
      return;
    }
    final raw = _controller.text.replaceAll(' ', '').trim();
    if (raw.isNotEmpty) {
      Navigator.pop(context);
      connect(context, raw);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final selectedBg =
        isDark ? const Color(0xFF1E293B) : const Color(0xFFEFF6FF);

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: SizedBox(
        width: 520,
        child: Focus(
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
              setState(() {
                if (list.isNotEmpty) {
                  _selected = (_selected + 1) % list.length;
                }
              });
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
              setState(() {
                if (list.isNotEmpty) {
                  _selected = (_selected - 1 + list.length) % list.length;
                }
              });
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              Navigator.pop(context);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: '搜索设备备注、ID、分组或主机名（↑↓选择，回车连接）',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() => _selected = 0),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: list.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 28),
                          child: Text(
                            _controller.text.trim().isEmpty
                                ? '暂无已保存设备，直接输入设备 ID 并回车连接'
                                : '未找到匹配设备，回车将尝试连接输入 ID',
                            style: TextStyle(fontSize: 12.5, color: muted),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final p = list[i];
                            final active = widget.activePeerIds.contains(p.id);
                            final group = DeviceBook.instance.groupOf(p.id);
                            final title = p.alias.isNotEmpty
                                ? p.alias
                                : (p.hostname.isNotEmpty ? p.hostname : p.id);
                            return Material(
                              color: i == _selected
                                  ? selectedBg
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              child: ListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                leading: Icon(
                                  Icons.computer_rounded,
                                  size: 20,
                                  color: active
                                      ? const Color(0xFF16A34A)
                                      : muted,
                                ),
                                title: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                    if (active) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF16A34A)
                                              .withOpacity(0.15),
                                          borderRadius:
                                              BorderRadius.circular(99),
                                        ),
                                        child: const Text(
                                          '已连接',
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: Color(0xFF16A34A),
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                subtitle: Text(
                                  [
                                    p.id,
                                    if (group.isNotEmpty) group,
                                    if (p.hostname.isNotEmpty &&
                                        p.hostname != title)
                                      p.hostname,
                                  ].join(' · '),
                                  style:
                                      TextStyle(fontSize: 11.5, color: muted),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: '文件传输',
                                      icon: const Icon(
                                          Icons.folder_copy_outlined,
                                          size: 16),
                                      onPressed: () =>
                                          _launch(p, fileTransfer: true),
                                    ),
                                    IconButton(
                                      tooltip: active ? '切换到会话' : '远程控制',
                                      icon: const Icon(
                                          Icons.arrow_forward_rounded,
                                          size: 16),
                                      onPressed: () => _launch(p),
                                    ),
                                  ],
                                ),
                                onTap: () => _launch(p),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
