import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_hbb/desktop/widgets/macos_system.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

class MacOSPermissionSnapshot {
  final bool screenRecording;
  final bool accessibility;
  final bool inputMonitoring;
  final bool appInstalled;
  final bool daemonInstalled;
  final bool serviceStopped;

  const MacOSPermissionSnapshot({
    required this.screenRecording,
    required this.accessibility,
    required this.inputMonitoring,
    this.appInstalled = true,
    required this.daemonInstalled,
    required this.serviceStopped,
  });

  static MacOSPermissionSnapshot readSync({bool serviceStopped = false}) {
    if (!isMacOS) {
      return const MacOSPermissionSnapshot(
        screenRecording: true,
        accessibility: true,
        inputMonitoring: true,
        appInstalled: true,
        daemonInstalled: true,
        serviceStopped: false,
      );
    }
    final appInstalled = bind.mainIsInstalled();
    return MacOSPermissionSnapshot(
      screenRecording: bind.mainIsCanScreenRecording(prompt: false),
      accessibility: bind.mainIsProcessTrusted(prompt: false),
      inputMonitoring: bind.mainIsCanInputMonitoring(prompt: false),
      appInstalled: appInstalled,
      daemonInstalled:
          appInstalled && bind.mainIsInstalledDaemon(prompt: false),
      serviceStopped: serviceStopped,
    );
  }

  /// Controlled-host essential permissions.
  Set<MacPermission> get missing => {
        if (!screenRecording) MacPermission.screenRecording,
        if (!accessibility) MacPermission.accessibility,
        if (!inputMonitoring) MacPermission.inputMonitoring,
      };

  bool get readyToBeControlled =>
      screenRecording && accessibility && !serviceStopped;

  int get missingControlledCount {
    var count = 0;
    if (!screenRecording) count++;
    if (!accessibility) count++;
    if (serviceStopped) count++;
    return count;
  }

  int get missingAllCount {
    var count = 0;
    if (!screenRecording) count++;
    if (!accessibility) count++;
    if (!inputMonitoring) count++;
    return count;
  }
}

Future<void> showMacOSPermissionDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.verified_user_outlined,
                      color: MyTheme.accent, size: 22),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '系统权限检测',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '按控制端 / 被控端实际需要授权即可。从系统设置返回本窗口后会自动重新检测。',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Theme.of(ctx)
                      .textTheme
                      .bodySmall
                      ?.color
                      ?.withOpacity(0.75),
                ),
              ),
              const SizedBox(height: 14),
              const Flexible(
                child: SingleChildScrollView(
                  child: MacOSPermissionPanel(
                    showTroubleshooting: true,
                    enablePolling: true,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class MacOSPermissionPanel extends StatefulWidget {
  final bool showTroubleshooting;
  final bool enablePolling;
  final ValueChanged<MacOSPermissionSnapshot>? onChanged;

  const MacOSPermissionPanel({
    Key? key,
    this.showTroubleshooting = true,
    this.enablePolling = false,
    this.onChanged,
  }) : super(key: key);

  @override
  State<MacOSPermissionPanel> createState() => _MacOSPermissionPanelState();
}

class _MacOSPermissionPanelState extends State<MacOSPermissionPanel>
    with WidgetsBindingObserver, WindowListener {
  MacOSPermissionSnapshot _snapshot = MacOSPermissionSnapshot.readSync();
  bool _checking = false;
  Timer? _pollTimer;
  final _location = AppLocation.current;
  ServiceState? _service;
  String _loginItem = 'unsupported';

  /// Permissions the user was sent to System Settings for.
  final _requested = <MacPermission>{};

  /// Permissions that worked once, so that one missing now points to a stale record.
  static const _grantedKey = 'olbel-granted-permissions';
  late final Set<String> _onceGranted = bind
      .mainGetLocalOption(key: _grantedKey)
      .split(',')
      .where((s) => s.isNotEmpty)
      .toSet();

  void _rememberGranted(MacOSPermissionSnapshot s) {
    if (!isMacOS) return;
    final granted = MacPermission.values
        .where((p) => !s.missing.contains(p))
        .map((p) => p.service);
    if (_onceGranted.containsAll(granted)) return;
    _onceGranted.addAll(granted);
    bind.mainSetLocalOption(key: _grantedKey, value: _onceGranted.join(','));
  }

  Set<MacPermission> get _maybeStale => {
        for (final p in _snapshot.missing)
          if (_requested.contains(p) || _onceGranted.contains(p.service)) p
      };

  Future<void> _refreshSystem() async {
    if (!isMacOS) return;
    try {
      final service = await readServiceState();
      final login = await RdPlatformChannel.instance.loginItemState();
      if (mounted && (service != _service || login != _loginItem)) {
        setState(() {
          _service = service;
          _loginItem = login;
        });
      }
    } catch (e) {
      debugPrint('Service state: $e');
    }
  }

  Future<void> _toggleLoginItem(bool enabled) async {
    try {
      final state = await RdPlatformChannel.instance.setLoginItem(enabled);
      if (mounted) setState(() => _loginItem = state);
      if (state == 'needsApproval') {
        showToast('请在系统设置的「登录项」里允许 olbel Desk');
        await launchUrl(Uri.parse(
            'x-apple.systempreferences:com.apple.LoginItems-Settings.extension'));
      }
    } on PlatformException catch (e) {
      showToast('设置失败：${e.message ?? e.code}');
    }
  }

  Future<void> _uninstallService() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('卸载系统后台服务？', style: TextStyle(fontSize: 17)),
        content: const SizedBox(
            width: 400,
            child: Text('会停止并删除随电脑启动的后台服务，需要输入管理员密码。olbel Desk 本身、设备记录和密码都会保留。\n\n'
                '正在连接本机的会话会断开，应用会自动重新打开，并处于「服务已停止」状态；'
                '点「启动服务」可改为仅在菜单栏后台运行。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('卸载')),
        ],
      ),
    );
    if (yes == true) await start_service(false);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (isDesktop) {
      windowManager.addListener(this);
    }
    _refresh();
    // Lightweight polling only when explicitly enabled (e.g. modal dialog beside System Settings).
    if (widget.enablePolling) {
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (isDesktop) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  @override
  void onWindowFocus() {
    _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    unawaited(_refreshSystem());
    final stopped = await mainGetBoolOption(kOptionStopService);
    if (!mounted) return;
    final next = MacOSPermissionSnapshot.readSync(serviceStopped: stopped);
    _rememberGranted(next);
    if (next.screenRecording != _snapshot.screenRecording ||
        next.accessibility != _snapshot.accessibility ||
        next.inputMonitoring != _snapshot.inputMonitoring ||
        next.daemonInstalled != _snapshot.daemonInstalled ||
        next.serviceStopped != _snapshot.serviceStopped) {
      setState(() => _snapshot = next);
      widget.onChanged?.call(next);
    }
  }

  Future<void> _manualRecheck() async {
    setState(() => _checking = true);
    await _refresh();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (mounted) {
      setState(() => _checking = false);
      showToast('已完成权限重新检测');
    }
  }

  Future<void> _openSettingsPane(String pane) async {
    final uri = Uri.parse(
        'x-apple.systempreferences:com.apple.preference.security?$pane');
    await launchUrl(uri);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderColor = isDark ? const Color(0xFF2B313D) : MyTheme.line;
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _buildSummaryChip(context),
            const Spacer(),
            TextButton.icon(
              onPressed: _checking ? null : _manualRecheck,
              icon: _checking
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('重新检测', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (isMacOS && _location.warning != null) ...[
          _notice(Icons.drive_file_move_outline, _location.warning!),
          const SizedBox(height: 8),
        ],
        if (_maybeStale.isNotEmpty) ...[
          _notice(
            Icons.build_circle_outlined,
            '「${_maybeStale.map((p) => p.label).join('、')}」曾经授权或刚刚设置过，但现在没有生效。'
            '如果系统设置里开关已经打开，多半是旧版本的授权记录失效了。',
            action: '修复授权',
            onAction: () => showPermissionRepairDialog(context, _snapshot.missing)
                .then((_) => _refresh()),
          ),
          const SizedBox(height: 8),
        ],
        _PermissionRow(
          icon: Icons.screen_share_outlined,
          title: '屏幕录制权限',
          roleTag: '被控端必需',
          roleRequired: true,
          purpose: '允许其他设备查看本机屏幕画面。若仅控制他人电脑，可暂不开启。',
          granted: _snapshot.screenRecording,
          borderColor: borderColor,
          muted: muted,
          onOpenSettings: () async {
            _requested.add(MacPermission.screenRecording);
            bind.mainIsCanScreenRecording(prompt: true);
            await _openSettingsPane('Privacy_ScreenCapture');
          },
          onRecheck: _manualRecheck,
        ),
        const SizedBox(height: 8),
        _PermissionRow(
          icon: Icons.accessibility_new_rounded,
          title: '辅助功能权限',
          roleTag: '被控端必需',
          roleRequired: true,
          purpose: '允许其他设备操作本机鼠标与键盘。缺少此权限会出现“能看画面但点不动”。',
          granted: _snapshot.accessibility,
          borderColor: borderColor,
          muted: muted,
          onOpenSettings: () async {
            _requested.add(MacPermission.accessibility);
            bind.mainIsProcessTrusted(prompt: true);
            await _openSettingsPane('Privacy_Accessibility');
          },
          onRecheck: _manualRecheck,
        ),
        const SizedBox(height: 8),
        _PermissionRow(
          icon: Icons.keyboard_outlined,
          title: '输入监控权限',
          roleTag: '控制端推荐',
          roleRequired: false,
          purpose: '控制远程电脑时拦截本机系统快捷键，避免本机和远程同时触发。',
          granted: _snapshot.inputMonitoring,
          borderColor: borderColor,
          muted: muted,
          onOpenSettings: () async {
            _requested.add(MacPermission.inputMonitoring);
            bind.mainIsCanInputMonitoring(prompt: true);
            await _openSettingsPane('Privacy_ListenEvent');
          },
          onRecheck: _manualRecheck,
        ),
        const SizedBox(height: 8),
        _PermissionRow(
          icon: Icons.web_asset_outlined,
          title: '菜单栏后台',
          roleTag: '被控端',
          roleRequired: false,
          purpose: _snapshot.serviceStopped
              ? '远程连接服务已停止，其他设备暂时无法连接本机。'
              : '关闭窗口后，本应用留在菜单栏继续提供连接；退出应用或注销后，其他设备就连不上本机。',
          granted: !_snapshot.serviceStopped,
          statusText: _snapshot.serviceStopped ? '已停止' : '可用',
          actionLabel: _snapshot.serviceStopped ? '启动服务' : null,
          borderColor: borderColor,
          muted: muted,
          onOpenSettings: _snapshot.serviceStopped
              ? () async {
                  await start_service(true);
                  await _refresh();
                }
              : null,
          onRecheck: _manualRecheck,
        ),
        const SizedBox(height: 8),
        _PermissionRow(
          icon: Icons.miscellaneous_services_outlined,
          title: '系统后台服务',
          roleTag: '可选',
          roleRequired: false,
          purpose: '随电脑启动，退出本应用、停在登录界面时仍可被连接。安装和卸载都需要管理员密码，不会自动安装。',
          granted: _service != ServiceState.installedNotRunning,
          statusText: switch (_service) {
            ServiceState.running => '运行中',
            ServiceState.installedNotRunning => '已安装，未运行',
            _ => '未安装',
          },
          actionLabel: _snapshot.daemonInstalled
              ? '卸载服务'
              : (_snapshot.appInstalled ? '安装服务' : null),
          borderColor: borderColor,
          muted: muted,
          onOpenSettings: _snapshot.daemonInstalled
              ? _uninstallService
              : (_snapshot.appInstalled
                  ? () async {
                      bind.mainIsInstalledDaemon(prompt: true);
                      await Future<void>.delayed(
                          const Duration(milliseconds: 500));
                      await _refresh();
                    }
                  : null),
          onRecheck: _manualRecheck,
        ),
        if (_loginItem != 'unsupported') ...[
          const SizedBox(height: 8),
          SwitchListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: borderColor)),
            title: const Text('登录后自动打开 olbel Desk',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            subtitle: Text(
                _loginItem == 'needsApproval'
                    ? '等待你在系统设置的「登录项」里允许'
                    : '默认关闭。登录这台 Mac 后自动启动本应用。',
                style: TextStyle(fontSize: 12, color: muted)),
            value: _loginItem != 'disabled',
            onChanged: _toggleLoginItem,
          ),
        ],
        if (widget.showTroubleshooting) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1B1F27) : const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.help_outline_rounded,
                        size: 16,
                        color: isDark
                            ? const Color(0xFF60A5FA)
                            : MyTheme.accent),
                    const SizedBox(width: 6),
                    const Text(
                      '连接后能看到画面，但无法点击或输入？',
                      style: TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '1. 确认被控端已开启「辅助功能」权限；更新版本后如仍失效，请先在系统设置移除再重新勾选。\n'
                  '2. 确认被控端没有停留在锁屏界面或系统登录界面。\n'
                  '3. 在远程工具栏中确认未开启「仅观看」模式，且对方已允许鼠标键盘控制。\n'
                  '4. 若刚开启「输入监控」权限，建议重启 olbel Desk 以完全生效。',
                  style: TextStyle(fontSize: 12, height: 1.55, color: muted),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _notice(IconData icon, String text,
      {String? action, VoidCallback? onAction}) {
    const color = Color(0xFFD97706);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 10),
        Expanded(
            child: Text(text, style: const TextStyle(fontSize: 12, height: 1.45))),
        if (action != null)
          TextButton(onPressed: onAction, child: Text(action)),
      ]),
    );
  }

  Widget _buildSummaryChip(BuildContext context) {
    final ready = _snapshot.readyToBeControlled;
    final color = ready ? const Color(0xFF16A34A) : const Color(0xFFD97706);
    final bg = color.withOpacity(0.12);
    final text = ready
        ? '被控必需权限已就绪'
        : '尚有 ${_snapshot.missingControlledCount} 项被控必需权限待处理';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            ready ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String roleTag;
  final bool roleRequired;
  final String purpose;
  final bool granted;
  final String? statusText;
  final String? actionLabel;
  final Color borderColor;
  final Color muted;
  final VoidCallback? onOpenSettings;
  final VoidCallback onRecheck;

  const _PermissionRow({
    required this.icon,
    required this.title,
    required this.roleTag,
    required this.roleRequired,
    required this.purpose,
    required this.granted,
    this.statusText,
    this.actionLabel,
    required this.borderColor,
    required this.muted,
    required this.onOpenSettings,
    required this.onRecheck,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final okColor = const Color(0xFF16A34A);
    final warnColor = const Color(0xFFD97706);
    final statusColor = granted ? okColor : warnColor;
    final displayStatus = statusText ?? (granted ? '已开启' : '未开启');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1B1F27) : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: granted ? borderColor : warnColor.withOpacity(0.45),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: statusColor.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 18, color: statusColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: (roleRequired ? MyTheme.accent : muted)
                            .withOpacity(0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        roleTag,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: roleRequired
                              ? (isDark
                                  ? const Color(0xFF60A5FA)
                                  : MyTheme.accent)
                              : muted,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        displayStatus,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  purpose,
                  style: TextStyle(fontSize: 12, color: muted, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (onOpenSettings != null && (!granted || actionLabel != null))
                SizedBox(
                  height: 30,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      textStyle: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                    onPressed: onOpenSettings,
                    child: Text(actionLabel ?? '前往系统设置'),
                  ),
                )
              else if (granted && isMacOS)
                SizedBox(
                  height: 28,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: onRecheck,
                    child: Text(
                      '重新检测',
                      style: TextStyle(fontSize: 11.5, color: muted),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact clickable troubleshooting dialog usable from RemotePage status banner.
Future<void> showCannotOperateTroubleshootingDialog(
  BuildContext context, {
  required String reasonTitle,
  required String reasonDetail,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.info_outline_rounded,
              color: Color(0xFFD97706), size: 22),
          const SizedBox(width: 8),
          Expanded(
              child: Text(reasonTitle, style: const TextStyle(fontSize: 16))),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(reasonDetail, style: const TextStyle(height: 1.5)),
            const SizedBox(height: 12),
            const Text('常见排查方法：',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 6),
            const Text(
              '• 被控端（macOS）：系统设置 → 隐私与安全性 → 辅助功能，勾选 olbel Desk。\n'
              '• 若被控端停留在锁屏或登录窗口，请先在对方电脑上解锁。\n'
              '• 在顶部工具栏「更多」中确认没有误开启「仅观看」模式。\n'
              '• 若被控端刚升级过应用，请在辅助功能列表中移除旧项后重新添加。',
              style: TextStyle(fontSize: 12.5, height: 1.55),
            ),
          ],
        ),
      ),
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}
