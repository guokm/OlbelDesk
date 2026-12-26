import 'dart:async';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

/// Snapshot of a file/folder dropped onto the remote desktop canvas.
class DroppedTransferItem {
  final String path;
  final String name;
  final bool isDir;
  final int size;

  const DroppedTransferItem({
    required this.path,
    required this.name,
    required this.isDir,
    required this.size,
  });
}

/// Manages a lazy companion `isFileTransfer: true` session scoped to a [RemotePage],
/// enabling true closed-loop Finder drag-and-drop file upload without re-dragging.
class RemoteInlineFileTransferManager {
  final FFI remoteFfi;
  final String peerId;
  final String password;
  final bool isSharedPassword;
  final bool forceRelay;

  FFI? _ftFfi;
  bool _disposed = false;
  Future<bool>? _opening;
  Completer<bool>? _readyCompleter;
  final RxBool panelExpanded = true.obs;
  final RxBool panelVisible = false.obs;
  final RxString lastTargetDir = ''.obs;
  final RxString statusText = ''.obs;
  final RxInt completedBatchCount = 0.obs;
  final Set<int> _notifiedDoneIds = {};
  Worker? _jobsWorker;

  RemoteInlineFileTransferManager({
    required this.remoteFfi,
    required this.peerId,
    this.password = '',
    this.isSharedPassword = false,
    this.forceRelay = false,
  });

  FileModel? get fileModel => _ftFfi?.fileModel;
  RxList<JobProgress> get jobs =>
      _ftFfi?.fileModel.jobController.jobTable ?? <JobProgress>[].obs;

  Future<bool> _ensureConnected() {
    if (_disposed || remoteFfi.closed) return Future.value(false);
    return _opening ??= _openChannel().whenComplete(() => _opening = null);
  }

  Future<bool> _openChannel() async {
    final previous = _ftFfi;
    if (previous != null && !previous.closed) {
      if (previous.fileModel.remoteController.directory.value.path.isNotEmpty) {
        return true;
      }
      await _closeChannel();
    }
    if (_disposed || remoteFfi.closed) return false;
    statusText.value = '正在建立文件传输通道...';
    final ftFfi = FFI(null)..connType = ConnType.fileTransfer;
    _ftFfi = ftFfi;
    final ready = Completer<bool>();
    _readyCompleter = ready;
    final directory = ftFfi.fileModel.remoteController.directory;
    final listener = ever<FileDirectory>(directory, (dir) {
      if (dir.path.isNotEmpty && !ready.isCompleted) ready.complete(true);
    });
    try {
      ftFfi.start(
        peerId,
        password: password,
        isSharedPassword: isSharedPassword,
        isFileTransfer: true,
        forceRelay: forceRelay,
      );
      _jobsWorker?.dispose();
      _jobsWorker = ever<List<JobProgress>>(
        ftFfi.fileModel.jobController.jobTable,
        (table) {
          for (final job in table) {
            if (job.state == JobState.done &&
                job.err != 'cancel' &&
                !_notifiedDoneIds.contains(job.id)) {
              _notifiedDoneIds.add(job.id);
              completedBatchCount.value++;
              showToast('文件已发送：${job.fileName}');
            }
          }
        },
      );
      final connected = directory.value.path.isNotEmpty ||
          await ready.future.timeout(const Duration(seconds: 10), onTimeout: () => false);
      if (connected && !_disposed && !remoteFfi.closed && !ftFfi.closed) {
        statusText.value = '';
        return true;
      }
    } catch (e) {
      debugPrint('File transfer connection failed: ${e.runtimeType}');
    } finally {
      listener.dispose();
      _readyCompleter = null;
    }
    await _closeChannel();
    if (!_disposed) statusText.value = '文件传输通道未就绪，请重试';
    return false;
  }

  /// Snapshot dropped items synchronously so callers never lose paths.
  static (List<DroppedTransferItem>, int skipped) snapshotDroppedFiles(
      List<XFile> files) {
    final items = <DroppedTransferItem>[];
    var skipped = 0;
    for (final f in files) {
      try {
        final isDir = FileSystemEntity.isDirectorySync(f.path);
        final size = isDir ? 0 : File(f.path).lengthSync();
        items.add(DroppedTransferItem(
          path: f.path,
          name: f.name.isNotEmpty ? f.name : p.basename(f.path),
          isDir: isDir,
          size: size,
        ));
      } catch (e) {
        skipped++;
        debugPrint('snapshotDroppedFiles skip ${f.path}: $e');
      }
    }
    return (items, skipped);
  }

  Future<void> handleDroppedFiles(
      BuildContext context, List<XFile> rawFiles) async {
    if (_disposed || rawFiles.isEmpty) return;
    if (remoteFfi.ffiModel.permissions['file'] == false) {
      showToast('对方未开启文件传输权限，无法发送文件');
      return;
    }
    final (items, skipped) = snapshotDroppedFiles(rawFiles);
    if (skipped > 0) {
      showToast('已跳过 $skipped 个无法读取的文件');
    }
    if (items.isEmpty) return;
    await showRemoteTargetPicker(context, items);
  }

  Future<void> showRemoteTargetPicker(
      BuildContext context, List<DroppedTransferItem> items) async {
    if (_disposed || items.isEmpty) return;
    final totalBytes = items.fold<int>(0, (sum, e) => sum + e.size);

    remoteFfi.dialogManager.show((setState, close, ctx) {
      return CustomAlertDialog(
        title: Row(
          children: [
            const Icon(Icons.upload_file_rounded,
                size: 20, color: MyTheme.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '发送 ${items.length} 个项目到远程电脑',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        content: _RemoteFileDropPickerBody(
          manager: this,
          items: items,
          totalBytes: totalBytes,
          onConfirm: (targetDir) {
            close();
            _sendToRemoteDir(items, targetDir);
          },
          onCancel: close,
        ),
        actions: const [],
        onCancel: close,
      );
    });
  }

  Future<void> _sendToRemoteDir(List<DroppedTransferItem> items, String targetDir) async {
    if (_disposed || remoteFfi.closed) return;
    if (remoteFfi.ffiModel.permissions['file'] == false) {
      showToast('对方已关闭文件传输权限');
      return;
    }
    final ft = _ftFfi;
    if (ft == null || ft.closed || targetDir.isEmpty ||
        ft.fileModel.remoteController.directory.value.path != targetDir) {
      showToast('远程目标目录未就绪，请重试');
      return;
    }
    lastTargetDir.value = targetDir;
    final selected = SelectedItems(isLocal: true);
    for (final it in items) {
      selected.add(Entry()
        ..path = it.path
        ..name = it.name
        ..entryType = it.isDir ? 2 : 4
        ..size = it.size);
    }
    final remoteOpts = ft.fileModel.remoteController.options.value;
    final targetData = DirectoryData(
      FileDirectory()..path = targetDir,
      remoteOpts,
    );
    panelVisible.value = true;
    panelExpanded.value = true;
    try {
      await ft.fileModel.localController.sendFiles(selected, targetData);
    } catch (e) {
      if (!_disposed) showToast('无法创建传输任务，请检查连接后重试');
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) ready.complete(false);
    await _closeChannel();
  }

  Future<void> _closeChannel() async {
    _notifiedDoneIds.clear();
    _jobsWorker?.dispose();
    _jobsWorker = null;
    if (_ftFfi != null) {
      final f = _ftFfi!;
      _ftFfi = null;
      if (!f.closed) await f.close(closeSession: true);
    }
  }
}

class _RemoteFileDropPickerBody extends StatefulWidget {
  final RemoteInlineFileTransferManager manager;
  final List<DroppedTransferItem> items;
  final int totalBytes;
  final ValueChanged<String> onConfirm;
  final VoidCallback onCancel;

  const _RemoteFileDropPickerBody({
    required this.manager,
    required this.items,
    required this.totalBytes,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  State<_RemoteFileDropPickerBody> createState() =>
      _RemoteFileDropPickerBodyState();
}

class _RemoteFileDropPickerBodyState extends State<_RemoteFileDropPickerBody> {
  bool _loading = true;
  bool _navigating = false;
  bool _failed = false;
  bool _showFiles = false;
  String _selectedDir = '';
  String _homeDir = '';
  bool _isRemoteWin = false;
  final List<String> _quickDirs = [];
  Worker? _dirWorker;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _dirWorker?.dispose();
    super.dispose();
  }

  Future<void> _browse(String path) async {
    final rc = widget.manager.fileModel?.remoteController;
    if (_navigating || rc == null) return;
    setState(() => _navigating = true);
    final ok = await rc.openDirectory(path);
    if (!mounted) return;
    setState(() {
      _selectedDir = rc.directory.value.path;
      _navigating = false;
    });
    if (!ok) showToast('无法打开该目录，请选择其他位置');
  }

  Future<void> _init() async {
    final ok = await widget.manager._ensureConnected();
    if (!mounted) return;
    if (!ok || widget.manager.fileModel == null) {
      setState(() {
        _loading = false;
        _failed = true;
      });
      return;
    }
    final rc = widget.manager.fileModel!.remoteController;
    _isRemoteWin = rc.options.value.isWindows;
    _homeDir = rc.directory.value.path;
    final entries = rc.directory.value.entries;
    _quickDirs.clear();
    if (_homeDir.isNotEmpty) {
      for (final candidate in ['Desktop', 'Downloads', 'Documents']) {
        final exists = entries.any(
            (e) => e.isDirectory && e.name.toLowerCase() == candidate.toLowerCase());
        if (exists) {
          _quickDirs.add(PathUtil.join(_homeDir, candidate, _isRemoteWin));
        }
      }
      _quickDirs.add(_homeDir);
    }
    final last = widget.manager.lastTargetDir.value;
    if (last.isNotEmpty && !_quickDirs.contains(last)) {
      _quickDirs.insert(0, last);
    }
    _selectedDir = _homeDir;
    _dirWorker = ever<FileDirectory>(rc.directory, (d) {
      if (mounted && d.path.isNotEmpty) {
        setState(() => _selectedDir = d.path);
      }
    });
    setState(() => _loading = false);
  }

  String _chipLabel(String fullPath) {
    if (fullPath == _homeDir) return '主目录';
    final base = fullPath.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? fullPath;
    if (base.toLowerCase() == 'desktop') return '桌面';
    if (base.toLowerCase() == 'downloads') return '下载';
    if (base.toLowerCase() == 'documents') return '文档';
    return base;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? const Color(0xFF2B313D) : MyTheme.line;
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 500),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1B1F27) : const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: () => setState(() => _showFiles = !_showFiles),
                  child: Row(
                    children: [
                      const Icon(Icons.inventory_2_outlined, size: 16),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '已暂存 ${widget.items.length} 项'
                          '${widget.totalBytes > 0 ? ' · ${readableFileSize(widget.totalBytes.toDouble())}' : ''}'
                          '（无需重新拖拽）',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                        ),
                      ),
                      Icon(_showFiles
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded, size: 18),
                    ],
                  ),
                ),
                if (_showFiles) ...[
                  const SizedBox(height: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 110),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: widget.items.length,
                      itemBuilder: (_, i) {
                        final it = widget.items[i];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            '${it.isDir ? '[文件夹]' : '[文件]'} ${it.name}',
                            style: TextStyle(fontSize: 12, color: muted),
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                    SizedBox(height: 10),
                    Text('正在连接远程文件通道并读取目录...',
                        style: TextStyle(fontSize: 12.5)),
                  ],
                ),
              ),
            )
          else if (_failed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '无法自动连接远程文件通道，请确认对方在线且允许文件传输，或直接打开完整文件管理器。',
                style: TextStyle(fontSize: 12.5, color: const Color(0xFFDC2626)),
              ),
            )
          else ...[
            const Text('选择远程保存目录',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: _quickDirs.map((dir) {
                final selected = _selectedDir == dir;
                return ChoiceChip(
                  label: Text(_chipLabel(dir), style: const TextStyle(fontSize: 12)),
                  selected: selected,
                  onSelected: (_) => _browse(dir),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: border),
              ),
              child: Row(
                children: [
                  const Icon(Icons.folder_open_rounded, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _selectedDir,
                      style: const TextStyle(fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Container(
              height: 160,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: border),
              ),
              child: Obx(() {
                final rc = widget.manager.fileModel?.remoteController;
                if (rc == null) return const SizedBox.shrink();
                final dirs = rc.directory.value.entries
                    .where((e) => e.isDirectory)
                    .toList();
                return ListView(
                  children: [
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.arrow_upward_rounded, size: 16),
                      title: const Text('返回上级目录', style: TextStyle(fontSize: 12.5)),
                      onTap: () => _browse('..'),
                    ),
                    ...dirs.map((d) => ListTile(
                          dense: true,
                          leading: const Icon(Icons.folder_rounded,
                              size: 16, color: Color(0xFF3B82F6)),
                          title: Text(d.name,
                              style: const TextStyle(fontSize: 12.5),
                              overflow: TextOverflow.ellipsis),
                          onTap: () => _browse(d.path),
                        )),
                  ],
                );
              }),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              dialogButton('取消', onPressed: widget.onCancel, isOutline: true),
              const SizedBox(width: 8),
              if (!_failed && !_loading)
                dialogButton(
                  '开始发送',
                  onPressed: _navigating || _selectedDir.isEmpty
                      ? null
                      : () => widget.onConfirm(_selectedDir),
                )
              else if (_failed) ...[
                dialogButton(translate('Retry'), onPressed: () {
                  setState(() {
                    _loading = true;
                    _failed = false;
                  });
                  _init();
                }),
                dialogButton(
                  '打开文件管理器',
                  onPressed: () {
                    widget.onCancel();
                    connect(context, widget.manager.peerId,
                        isFileTransfer: true);
                  },
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Collapsible floating transfer progress card inside RemotePage.
class RemoteInlineTransferCard extends StatelessWidget {
  final RemoteInlineFileTransferManager manager;

  const RemoteInlineTransferCard({Key? key, required this.manager})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Obx(() {
      if (!manager.panelVisible.value || manager.jobs.isEmpty) {
        return const SizedBox.shrink();
      }
      final list = manager.jobs;
      final activeCount =
          list.where((j) => j.state == JobState.inProgress).length;
      final doneCount =
          list.where((j) => j.state == JobState.done && j.err != 'cancel').length;

      if (!manager.panelExpanded.value) {
        return Material(
          color: isDark ? const Color(0xE61E293B) : const Color(0xF5FFFFFF),
          borderRadius: BorderRadius.circular(20),
          elevation: 6,
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => manager.panelExpanded.value = true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    activeCount > 0
                        ? Icons.sync_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 16,
                    color: activeCount > 0
                        ? const Color(0xFF3B82F6)
                        : const Color(0xFF16A34A),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    activeCount > 0
                        ? '正在传输 $activeCount 项'
                        : '传输完成 $doneCount/${list.length}',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      return Material(
        color: isDark ? const Color(0xF21E293B) : const Color(0xFAFFFFFF),
        borderRadius: BorderRadius.circular(12),
        elevation: 10,
        child: Container(
          width: 310,
          constraints: const BoxConstraints(maxHeight: 260),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: isDark ? const Color(0xFF334155) : MyTheme.line),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 6, 6),
                child: Row(
                  children: [
                    const Icon(Icons.swap_vert_rounded,
                        size: 16, color: Color(0xFF3B82F6)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        activeCount > 0
                            ? '文件传输中（$doneCount/${list.length}）'
                            : '文件传输记录（${list.length}）',
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: '收起',
                      icon: const Icon(Icons.remove_rounded, size: 16),
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints.tightFor(width: 24, height: 24),
                      onPressed: () => manager.panelExpanded.value = false,
                    ),
                    IconButton(
                      tooltip: '隐藏',
                      icon: const Icon(Icons.close_rounded, size: 16),
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints.tightFor(width: 24, height: 24),
                      onPressed: () => manager.panelVisible.value = false,
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final job = list[i];
                    final isErr = job.state == JobState.error;
                    final isCancelled = job.err == 'cancel';
                    final isDone = job.state == JobState.done && !isCancelled;
                    final statusLabel = isCancelled
                        ? '已取消'
                        : (isDone
                            ? '已完成'
                            : (isErr
                                ? '失败'
                                : '${readableFileSize(job.speed)}/s ${job.etaText.isNotEmpty ? "· ${job.etaText}" : ""}'));
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  job.fileName,
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (isErr)
                                InkWell(
                                  onTap: () => manager.fileModel?.jobController
                                      .retryJob(
                                    job.id,
                                    peerVersion:
                                        manager.remoteFfi.ffiModel.pi.version,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4),
                                    child: Text(
                                      translate('Retry'),
                                      style: const TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFF3B82F6)),
                                    ),
                                  ),
                                ),
                              if (job.state == JobState.inProgress)
                                InkWell(
                                  onTap: () {
                                    job.state = JobState.done;
                                    job.err = 'cancel';
                                    manager.fileModel?.jobController
                                        .cancelJob(job.id);
                                    manager.fileModel?.jobController.jobTable
                                        .refresh();
                                  },
                                  child: const Padding(
                                    padding:
                                        EdgeInsets.symmetric(horizontal: 4),
                                    child: Text(
                                      '取消',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFFDC2626)),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(
                            value: isCancelled
                                ? 0
                                : (isDone ? 1.0 : job.percent),
                            minHeight: 3,
                            backgroundColor: isDark
                                ? const Color(0xFF334155)
                                : const Color(0xFFE2E8F0),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: isErr
                                  ? const Color(0xFFDC2626)
                                  : (isDark
                                      ? const Color(0xFF94A3B8)
                                      : const Color(0xFF64748B)),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}
