import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/desktop/pages/file_manager_page.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/close_transfers_dialog.dart';
import 'package:flutter_hbb/models/transfer_history.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

import '../../models/platform_model.dart';

/// File Transfer for multi tabs
class FileManagerTabPage extends StatefulWidget {
  final Map<String, dynamic> params;

  const FileManagerTabPage({Key? key, required this.params}) : super(key: key);

  @override
  State<FileManagerTabPage> createState() => _FileManagerTabPageState(params);
}

class _FileManagerTabPageState extends State<FileManagerTabPage> {
  DesktopTabController get tabController => Get.find<DesktopTabController>();

  static const IconData selectedIcon = Icons.file_copy_sharp;
  static const IconData unselectedIcon = Icons.file_copy_outlined;

  _FileManagerTabPageState(Map<String, dynamic> params) {
    Get.put(DesktopTabController(tabType: DesktopTabType.fileTransfer));
    tabController.onSelected = (id) {
      WindowController.fromWindowId(windowId())
          .setTitle(getWindowNameWithId(id));
    };
    tabController.onRemoved = (_, id) => onRemoveId(id);
    tabController.add(TabInfo(
        key: params['id'],
        label: params['id'],
        selectedIcon: selectedIcon,
        unselectedIcon: unselectedIcon,
        onTabCloseButton: () async {
          if (await desktopTryShowTabAuditDialogCloseCancelled(
            id: params['id'],
            tabController: tabController,
          )) {
            return;
          }
          await _closeTab(params['id']);
        },
        page: FileManagerPage(
          key: ValueKey(params['id']),
          id: params['id'],
          password: params['password'],
          loginMethod: params['loginMethod'] ?? '',
          isSharedPassword: params['isSharedPassword'],
          tabController: tabController,
          forceRelay: params['forceRelay'],
          connToken: params['connToken'],
        )));
  }

  @override
  void initState() {
    super.initState();

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      debugPrint(
          "[FileTransfer] call ${call.method} from window $fromWindowId to ${windowId()}");
      // for simplify, just replace connectionId
      if (call.method == kWindowEventNewFileTransfer) {
        final args = jsonDecode(call.arguments);
        final id = args['id'];
        _finishInBackground?.cancel();
        _finishInBackground = null;
        windowOnTop(windowId());
        tabController.add(TabInfo(
            key: id,
            label: id,
            selectedIcon: selectedIcon,
            unselectedIcon: unselectedIcon,
            onTabCloseButton: () async {
              if (await desktopTryShowTabAuditDialogCloseCancelled(
                id: id,
                tabController: tabController,
              )) {
                return;
              }
              await _closeTab(id);
            },
            page: FileManagerPage(
              key: ValueKey(id),
              id: id,
              password: args['password'],
              loginMethod: args['loginMethod'] ?? '',
              isSharedPassword: args['isSharedPassword'],
              tabController: tabController,
              forceRelay: args['forceRelay'],
              connToken: args['connToken'],
            )));
      } else if (call.method == kWindowEventActiveSession) {
        final peerId = '${call.arguments ?? ''}';
        if (peerId.isNotEmpty &&
            tabController.state.value.tabs.any((t) => t.key == peerId)) {
          _finishInBackground?.cancel();
          _finishInBackground = null;
          tabController.jumpToByKey(peerId);
          windowOnTop(windowId());
          return true;
        }
        return false;
      } else if (call.method == kWindowEventFtGetJobs) {
        final rows = <Map<String, dynamic>>[];
        for (final id in _tabIds) {
          if (!Get.isRegistered<FFI>(tag: 'ft_$id')) continue;
          final jc = Get.find<FFI>(tag: 'ft_$id').fileModel.jobController;
          for (final j in jc.jobTable) {
            if (j.type != JobType.transfer) continue;
            final pct = j.totalSize > 0
                ? (j.finishedSize / j.totalSize).clamp(0.0, 1.0)
                : 0.0;
            rows.add({
              'peerId': id,
              'jobId': j.id,
              'fileName': j.fileName,
              'localPath': j.to,
              'remotePath': j.remote,
              'download': j.isRemoteToLocal,
              'state': j.state.name,
              'totalSize': j.totalSize,
              'finishedSize': j.finishedSize,
              'speed': j.speed,
              'percent': pct,
              'err': j.err,
              'isDir': j.isDir,
            });
          }
        }
        return jsonEncode(rows);
      } else if (call.method == kWindowEventFtJobAction) {
        final args = jsonDecode(call.arguments) as Map;
        final peerId = '${args['peerId'] ?? ''}';
        final jobId = args['jobId'] is int ? args['jobId'] as int : -1;
        final action = '${args['action'] ?? ''}';
        if (peerId.isEmpty ||
            jobId < 0 ||
            !Get.isRegistered<FFI>(tag: 'ft_$peerId')) {
          return false;
        }
        final jc = Get.find<FFI>(tag: 'ft_$peerId').fileModel.jobController;
        switch (action) {
          case 'pause':
            await jc.pauseJob(jobId);
            return true;
          case 'resume':
            jc.resumeJob(jobId);
            return true;
          case 'cancel':
            await jc.cancelJob(jobId);
            return true;
          default:
            return false;
        }
      } else if (call.method == kWindowEventFtRepeat) {
        final args = jsonDecode(call.arguments) as Map;
        final record = TransferRecord.fromJson(args);
        if (record == null || !Get.isRegistered<FFI>(tag: 'ft_${record.peerId}')) {
          return false;
        }
        final jc =
            Get.find<FFI>(tag: 'ft_${record.peerId}').fileModel.jobController;
        await jc.repeat(record);
        return true;
      } else if (call.method == "onDestroy") {
        tabController.clear();
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      }
    });
    Future.delayed(Duration.zero, () {
      restoreWindowPosition(WindowType.FileTransfer, windowId: windowId());
    });
  }

  @override
  Widget build(BuildContext context) {
    final child = Scaffold(
        backgroundColor: Theme.of(context).cardColor,
        body: DesktopTab(
          controller: tabController,
          onWindowCloseButton: handleWindowCloseButton,
          tail: const AddButton(),
          selectedBorderColor: MyTheme.accent,
          labelGetter: DesktopTab.tablabelGetter,
        ));
    final tabWidget = isLinux
        ? buildVirtualWindowFrame(context, child)
        : workaroundWindowBorder(
            context,
            Container(
              decoration: BoxDecoration(
                  border: Border.all(color: MyTheme.color(context).border!)),
              child: child,
            ));
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : SubWindowDragToResizeArea(
            child: tabWidget,
            resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
            enableResizeEdges: subWindowManagerEnableResizeEdges,
            windowId: stateGlobal.windowId,
          );
  }

  void onRemoveId(String id) {
    if (tabController.state.value.tabs.isEmpty) {
      WindowController.fromWindowId(windowId()).close();
    }
  }

  int windowId() {
    return widget.params["windowId"];
  }

  Timer? _finishInBackground;

  @override
  void dispose() {
    _finishInBackground?.cancel();
    super.dispose();
  }

  List<JobController> _controllers(Iterable<String> ids) => [
        for (final id in ids)
          if (Get.isRegistered<FFI>(tag: 'ft_$id'))
            Get.find<FFI>(tag: 'ft_$id').fileModel.jobController
      ];

  Iterable<String> get _tabIds =>
      tabController.state.value.tabs.map((t) => t.key).toList();

  Future<void> _closeTab(String id) async {
    if (await _mayClose([id], canHide: _tabIds.length == 1)) {
      tabController.closeBy(id);
    }
  }

  /// Asks what becomes of the running transfers. False when the window stays, or was hidden to
  /// finish them.
  Future<bool> _mayClose(Iterable<String> ids, {required bool canHide}) async {
    final jobs = _controllers(ids);
    final count = jobs.fold(0, (n, c) => n + c.activeTransfers.length);
    if (count == 0) return true;
    // A hidden window goes on working as long as the process does. Elsewhere, and next to the
    // system service, the process ends with its last visible window.
    final background = canHide &&
        isMacOS &&
        !bind.mainIsInstalledDaemon(prompt: false) &&
        jobs.any((c) => c.hasRunningTransfer);
    if (!mounted) return false;
    final choice = await showDialog<CloseTransfers>(
        context: context,
        builder: (_) =>
            CloseTransfersDialog(count: count, background: background));
    switch (choice) {
      case null:
        return false;
      case CloseTransfers.background:
        await WindowController.fromWindowId(windowId()).hide();
        await rustDeskWinManager
            .call(WindowType.Main, kWindowEventHide, {'id': windowId()});
        _finishInBackground?.cancel();
        _finishInBackground =
            Timer.periodic(const Duration(seconds: 1), (timer) {
          if (_controllers(_tabIds).any((c) => c.hasRunningTransfer)) return;
          timer.cancel();
          _finishInBackground = null;
          tabController.clear();
        });
        return false;
      case CloseTransfers.keep:
        return true;
      case CloseTransfers.cancel:
        await Future.wait(jobs.map((c) => c.cancelActiveTransfers()));
        return true;
    }
  }

  Future<bool> handleWindowCloseButton() async {
    if (!await _mayClose(_tabIds, canHide: true)) return false;
    final connLength = tabController.state.value.tabs.length;
    if (connLength == 1) {
      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: tabController.state.value.tabs[0].key,
        tabController: tabController,
      )) {
        return false;
      }
    }
    if (connLength <= 1) {
      tabController.clear();
      return true;
    } else {
      final bool res;
      if (!option2bool(kOptionEnableConfirmClosingTabs,
          bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs))) {
        res = true;
      } else {
        res = await closeConfirmDialog();
      }
      if (res) {
        tabController.clear();
      }
      return res;
    }
  }
}
