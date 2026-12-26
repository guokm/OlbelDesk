import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';

const kBundleId = 'com.olbel.desk';

/// Where this copy of the app runs from.
enum AppLocation {
  /// In an Applications folder.
  installed,

  /// Straight from the opened disk image, gone once that is ejected.
  diskImage,

  /// macOS runs a random read-only copy because the app was not moved after the download.
  translocated,
  elsewhere;

  static AppLocation of(String executable, {String? home}) {
    if (executable.contains('/AppTranslocation/')) return translocated;
    if (executable.startsWith('/Volumes/')) return diskImage;
    if (executable.startsWith('/Applications/') ||
        (home != null && executable.startsWith('$home/Applications/'))) {
      return installed;
    }
    return elsewhere;
  }

  static AppLocation get current =>
      of(Platform.resolvedExecutable, home: Platform.environment['HOME']);

  String? get warning => switch (this) {
        installed => null,
        diskImage => '当前直接从安装包（DMG）里运行。请先把 olbel Desk 拖到「应用程序」文件夹，推出安装包后再打开，'
            '否则授权和后台服务都会失效。',
        translocated => '系统正在临时位置运行本应用。请退出后把 olbel Desk 移到「应用程序」文件夹，再重新打开并授权。',
        elsewhere => '本应用不在「应用程序」文件夹里。移动位置后，系统可能要求重新授权，后台服务也无法安装。',
      };
}

/// A macOS privacy permission this app uses, by its tccutil name.
enum MacPermission {
  screenRecording('ScreenCapture', '屏幕录制', 'Privacy_ScreenCapture'),
  accessibility('Accessibility', '辅助功能', 'Privacy_Accessibility'),
  inputMonitoring('ListenEvent', '输入监控', 'Privacy_ListenEvent');

  const MacPermission(this.service, this.label, this.pane);
  final String service;
  final String label;
  final String pane;
}

typedef CommandRunner = Future<ProcessResult> Function(
    String executable, List<String> arguments);

/// Removes the records of this app, and of no other, for [permissions]. Returns the failures.
Future<List<MacPermission>> resetPermissions(Iterable<MacPermission> permissions,
    {CommandRunner run = Process.run}) async {
  final failed = <MacPermission>[];
  for (final p in permissions) {
    try {
      final r = await run('/usr/bin/tccutil', ['reset', p.service, kBundleId]);
      if (r.exitCode != 0) failed.add(p);
    } catch (e) {
      debugPrint('tccutil: $e');
      failed.add(p);
    }
  }
  return failed;
}

enum ServiceState { notInstalled, installedNotRunning, running }

/// Whether `launchctl print` describes a running job.
bool launchctlSaysRunning(int exitCode, String output) =>
    exitCode == 0 && RegExp(r'^\s*state = running\s*$', multiLine: true).hasMatch(output);

/// The background service that starts with the computer, not the menu bar item of this process.
Future<ServiceState> readServiceState({CommandRunner run = Process.run}) async {
  if (!bind.mainIsInstalledDaemon(prompt: false)) {
    return ServiceState.notInstalled;
  }
  final uid = (await run('/usr/bin/id', ['-u'])).stdout.toString().trim();
  for (final job in [
    'system/com.olbel.OlbelDesk_service',
    'gui/$uid/com.olbel.OlbelDesk_server'
  ]) {
    final r = await run('/bin/launchctl', ['print', job]);
    if (!launchctlSaysRunning(r.exitCode, r.stdout.toString())) {
      return ServiceState.installedNotRunning;
    }
  }
  return ServiceState.running;
}

/// Quits, asking first when a connection would end, and opens the app again.
Future<void> restartApp() async {
  final app = Platform.resolvedExecutable.split('/Contents/MacOS/').first;
  await Process.start(
      '/bin/sh',
      [
        '-c',
        r'i=0; while kill -0 "$1" 2>/dev/null; do i=$((i+1)); [ $i -gt 150 ] && exit; sleep 0.2; done; open "$2"',
        'sh',
        '$pid',
        app
      ],
      mode: ProcessStartMode.detached);
  await RdPlatformChannel.instance.requestQuit();
}

class ConnectionCounts {
  final int outgoing;

  /// Null when the server process does not answer.
  final int? incoming;
  const ConnectionCounts(this.outgoing, this.incoming);

  factory ConnectionCounts.parse(String raw) {
    try {
      final json = jsonDecode(raw);
      return ConnectionCounts(json['outgoing'] as int, json['incoming'] as int?);
    } catch (_) {
      return const ConnectionCounts(0, null);
    }
  }

  static Future<ConnectionCounts> read() async =>
      ConnectionCounts.parse(await bind.mainGetCommon(key: 'olbel-connections'));

  /// What quitting would interrupt, or empty. The system service outlives this process, and with
  /// it the connections to this computer.
  String quitWarning({required bool hasService}) {
    final parts = [
      if (outgoing > 0) '$outgoing 个正在进行的远程会话',
      if (!hasService && (incoming ?? 0) > 0) '$incoming 个正在连接本机的会话',
    ];
    return parts.isEmpty ? '' : '退出会中断${parts.join('和')}，确定要退出吗？';
  }

  String get summary => [
        if (outgoing > 0) '正在控制 $outgoing 台',
        if ((incoming ?? 0) > 0) '被 $incoming 个连接访问',
        if (outgoing == 0 && (incoming ?? 0) == 0) '没有活动连接',
      ].join(' · ');
}

String serverStatusText() => switch (stateGlobal.svcStatus.value) {
      SvcStatus.ready => '已就绪',
      SvcStatus.connecting => '正在连接服务器',
      SvcStatus.notReady => '未连接服务器',
    };

Timer? _statusTimer;

/// Answers the menu bar item and quit requests. Main window only.
Future<void> initMacOSBackground() async {
  if (!isMacOS) return;
  await RdPlatformChannel.instance.initBackground(
    onOpen: () => windowOnTop(null),
    onSettings: () async {
      await windowOnTop(null);
      DesktopTabPage.onAddSetting();
    },
    onStatus: () async {
      await windowOnTop(null);
      final context = globalKey.currentContext;
      if (context != null && context.mounted) {
        await showConnectionStatusDialog(context);
      }
    },
    confirmQuit: () async => (await ConnectionCounts.read())
        .quitWarning(hasService: bind.mainIsInstalledDaemon(prompt: false)),
    // Closing the windows ends their sessions properly, the other side is told at once.
    prepareQuit: () => rustDeskWinManager.closeAllSubWindows(),
    onBackground: (active) {
      _statusTimer?.cancel();
      if (!active) return;
      Future<void> update() async {
        final counts = await ConnectionCounts.read();
        await RdPlatformChannel.instance
            .setBackgroundStatus('${serverStatusText()} · ${counts.summary}');
      }

      update();
      _statusTimer = Timer.periodic(const Duration(seconds: 3), (_) => update());
    },
  );
}

Future<void> showConnectionStatusDialog(BuildContext context) =>
    showDialog<void>(
        context: context, builder: (_) => const _ConnectionStatusDialog());

class _ConnectionStatusDialog extends StatefulWidget {
  const _ConnectionStatusDialog();

  @override
  State<_ConnectionStatusDialog> createState() =>
      _ConnectionStatusDialogState();
}

class _ConnectionStatusDialogState extends State<_ConnectionStatusDialog> {
  ConnectionCounts? counts;
  ServiceState? service;
  late final Timer timer;

  @override
  void initState() {
    super.initState();
    refresh();
    timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    final c = await ConnectionCounts.read();
    final s = await readServiceState();
    if (mounted) {
      setState(() {
        counts = c;
        service = s;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = counts;
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            SizedBox(
                width: 110,
                child: Text(label,
                    style: TextStyle(color: Theme.of(context).hintColor))),
            Expanded(child: Text(value)),
          ]),
        );
    return AlertDialog(
      title: const Text('连接状态', style: TextStyle(fontSize: 17)),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          row('服务器', serverStatusText()),
          row('正在控制', c == null ? '…' : '${c.outgoing} 台设备'),
          row(
              '正在访问本机',
              c == null
                  ? '…'
                  : c.incoming == null
                      ? '本机服务没有运行'
                      : '${c.incoming} 个连接'),
          row(
              '运行方式',
              switch (service) {
                null => '…',
                ServiceState.running => '系统后台服务，退出本应用后仍可被连接',
                ServiceState.installedNotRunning => '系统后台服务已安装，但没有运行',
                ServiceState.notInstalled => '菜单栏后台，退出本应用后无法被连接',
              }),
        ]),
      ),
      actions: [
        if ((c?.incoming ?? 0) > 0)
          TextButton(
              onPressed: () async {
                await bind.mainSetCommon(
                    key: 'olbel-close-incoming', value: '');
                showToast('已断开访问本机的连接');
                await refresh();
              },
              child: const Text('断开访问本机的连接')),
        FilledButton(
            onPressed: () => Navigator.pop(context), child: const Text('关闭'))
      ],
    );
  }
}

/// Lets the user pick which of this app's own permission records to remove, and confirm it.
Future<void> showPermissionRepairDialog(
        BuildContext context, Set<MacPermission> missing) =>
    showDialog<void>(
        context: context, builder: (_) => PermissionRepairDialog(missing));

class PermissionRepairDialog extends StatefulWidget {
  final Set<MacPermission> missing;
  final CommandRunner run;
  const PermissionRepairDialog(this.missing,
      {super.key, this.run = Process.run});

  @override
  State<PermissionRepairDialog> createState() => _PermissionRepairDialogState();
}

class _PermissionRepairDialogState extends State<PermissionRepairDialog> {
  final selected = <MacPermission>{};
  bool confirming = false;
  bool busy = false;
  List<MacPermission>? failed;

  Future<void> reset() async {
    setState(() => busy = true);
    final f = await resetPermissions(selected, run: widget.run);
    if (mounted) {
      setState(() {
        busy = false;
        failed = f;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final names = selected.map((p) => p.label).join('、');
    final Widget body;
    final List<Widget> actions;
    final cancel = TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: Text(failed == null ? '取消' : '稍后重启'));
    if (failed != null) {
      final ok = selected.difference(failed!.toSet());
      body = Text([
        if (ok.isNotEmpty) '已清除：${ok.map((p) => p.label).join('、')}。',
        if (failed!.isNotEmpty)
          '没有成功：${failed!.map((p) => p.label).join('、')}。请在系统设置里选中 olbel Desk，点「−」移除。',
        '接下来重新启动 olbel Desk，按提示重新打开开关。',
      ].join('\n'));
      actions = [
        cancel,
        FilledButton(onPressed: restartApp, child: const Text('重新启动')),
      ];
    } else if (confirming) {
      body = Text('将清除 olbel Desk 的「$names」授权记录。\n\n'
          '• 只影响 olbel Desk，不会改动其他应用。\n'
          '• 清除后需要重新授权，在此之前相关功能不可用。');
      actions = [
        TextButton(
            onPressed: busy ? null : () => setState(() => confirming = false),
            child: const Text('返回')),
        FilledButton(
            onPressed: busy ? null : reset, child: const Text('确认清除')),
      ];
    } else {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('系统设置里开关已经打开，这里仍显示未开启，通常是旧版本留下的授权记录失效了。'
              '选择要清除并重新授权的项目：'),
          const SizedBox(height: 8),
          for (final p in MacPermission.values)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(p.label),
              subtitle:
                  Text(widget.missing.contains(p) ? '未生效' : '工作正常，无需清除'),
              value: selected.contains(p),
              onChanged: (v) => setState(
                  () => v == true ? selected.add(p) : selected.remove(p)),
            ),
        ],
      );
      actions = [
        cancel,
        FilledButton(
            onPressed: selected.isEmpty
                ? null
                : () => setState(() => confirming = true),
            child: const Text('下一步')),
      ];
    }
    return AlertDialog(
      title: const Text('修复失效的授权', style: TextStyle(fontSize: 17)),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: body)),
      actions: actions,
    );
  }
}
