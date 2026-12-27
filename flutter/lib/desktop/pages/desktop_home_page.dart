import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/autocomplete.dart';
import 'package:flutter_hbb/common/widgets/custom_password.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import '../widgets/ad_banner.dart';
import '../widgets/ad_sidebar.dart';
import '../widgets/home_scroll_pane.dart';
import '../widgets/transfer_history_dialog.dart';
import '../widgets/update_card.dart';
import '../widgets/local_devices.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/connection_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/desktop/pages/transfer_center_page.dart';
import 'package:flutter_hbb/desktop/widgets/macos_permission_panel.dart';
import 'package:flutter_hbb/desktop/widgets/quick_connect_dialog.dart';
import 'package:flutter_hbb/desktop/widgets/material_mod_popup_menu.dart'
    as mod_menu;
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/mcp/mcp_manager.dart';
import 'package:flutter_hbb/models/connection_history.dart';
import 'package:flutter_hbb/models/device_book.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/session_recovery.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

enum _HomeNavSection {
  remoteControl,
  myDevices,
  recent,
  fileTransfer,
  settings,
}

class DesktopHomePage extends StatefulWidget {
  const DesktopHomePage({Key? key}) : super(key: key);

  @override
  State<DesktopHomePage> createState() => _DesktopHomePageState();
}

class _DesktopHomePageState extends State<DesktopHomePage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver, WindowListener {
  final _leftPaneScrollController = ScrollController();

  @override
  bool get wantKeepAlive => true;
  var systemError = '';
  StreamSubscription? _uniLinksSubscription;
  var svcStopped = false.obs;
  Timer? _updateTimer;
  int _permissionTicks = 0;

  _HomeNavSection _activeSection = _HomeNavSection.remoteControl;
  bool _showTempPassword = false;
  MacOSPermissionSnapshot _macPerms = MacOSPermissionSnapshot.readSync();

  final _idController = IDTextEditingController();
  final _idEditingController = TextEditingController();
  final _idFocusNode = FocusNode();
  final _allPeersLoader = AllPeersLoader();
  Iterable<Peer> _autocompleteOpts = const Iterable<Peer>.empty();

  final RxBool _block = false.obs;
  final GlobalKey _childKey = GlobalKey();
  final _ftIdController = IDTextEditingController();
  final _searchController = TextEditingController();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isIncomingOnly = bind.isIncomingOnly();
    if (isIncomingOnly) {
      return _buildBlock(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [_buildIncomingOnlyPane(context)],
        ),
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor = isDark ? const Color(0xFF2B313D) : MyTheme.line;
    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyK,
            meta: isMacOS, control: !isMacOS): _openQuickConnect,
      },
      child: _buildBlock(
        child: ChangeNotifierProvider.value(
          value: gFFI.serverModel,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildSidebar(context, isDark, dividerColor),
              VerticalDivider(width: 1, thickness: 1, color: dividerColor),
              Expanded(
                child: Container(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: _buildMainContent(context, isDark, dividerColor),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openQuickConnect() {
    final seen = <String>{};
    final peers = <Peer>[];
    for (final list in [
      gFFI.favoritePeersModel.peers,
      gFFI.recentPeersModel.peers,
      gFFI.abModel.allPeers(),
      gFFI.lanPeersModel.peers,
    ]) {
      for (final p in list) {
        if (seen.add(p.id)) peers.add(p);
      }
    }
    showQuickConnectDialog(context, peers: peers);
  }

  void _checkRecoverableSessions() {
    final saved = SessionRecovery.load();
    if (saved.isEmpty || !mounted) return;
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复上次未正常结束的连接', style: TextStyle(fontSize: 17)),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('检测到上次未正常结束的远程连接，是否恢复？\n恢复时仍需重新通过正常身份验证。',
                  style: TextStyle(fontSize: 13)),
              const SizedBox(height: 10),
              for (final s in saved.take(8))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    s.alias.isNotEmpty ? '• ${s.alias}（${s.peerId}）' : '• ${s.peerId}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('忽略'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    ).then((restore) async {
      await SessionRecovery.clearAll();
      if (restore == true && mounted) {
        for (final s in saved) {
          connect(context, s.peerId);
        }
      }
    });
  }

  void _showConnectionHistoryDialog() {
    var records = ConnectionHistory.load();
    var enabled = ConnectionHistory.enabled;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setInner) => AlertDialog(
          title: const Text('本地连接历史', style: TextStyle(fontSize: 17)),
          content: SizedBox(
            width: 540,
            height: 360,
            child: Column(
              children: [
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('记录本地连接历史（不含密码、剪贴板和画面）',
                      style: TextStyle(fontSize: 12.5)),
                  value: enabled,
                  onChanged: (v) async {
                    await ConnectionHistory.setEnabled(v);
                    setInner(() => enabled = v);
                  },
                ),
                const Divider(height: 1),
                Expanded(
                  child: records.isEmpty
                      ? const Center(child: Text('暂无连接历史'))
                      : ListView.separated(
                          itemCount: records.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final r = records[i];
                            final label = switch (r.result) {
                              ConnectionOutcome.connected => '已连接',
                              ConnectionOutcome.failed => '失败',
                              ConnectionOutcome.cancelled => '已取消',
                            };
                            return ListTile(
                              dense: true,
                              title: Text(
                                  r.alias.isNotEmpty
                                      ? '${r.alias}（${r.peerId}）'
                                      : r.peerId),
                              subtitle: Text(
                                [
                                  label,
                                  '时长 ${r.durationSec}s',
                                  formatLastConnected(r.startedAtMs ~/ 1000),
                                  if (r.disconnectReason.isNotEmpty)
                                    r.disconnectReason,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: records.isEmpty
                  ? null
                  : () async {
                      await ConnectionHistory.clear();
                      setInner(() => records = []);
                    },
              child: const Text('清空历史'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBlock({required Widget child}) {
    return buildRemoteBlock(
        block: _block, mask: true, use: canBeBlocked, child: child);
  }

  Widget _buildSidebar(BuildContext context, bool isDark, Color dividerColor) {
    final sidebarBg =
        isDark ? const Color(0xFF171A21) : const Color(0xFFF6F8FB);
    final isOutgoingOnly = bind.isOutgoingOnly();
    return Container(
      width: 192,
      color: sidebarBg,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              children: [
                SizedBox(height: 30, child: loadLogo()),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _navItem(
            context,
            section: _HomeNavSection.remoteControl,
            icon: Icons.desktop_mac_rounded,
            label: '远程控制',
          ),
          const SizedBox(height: 4),
          _navItem(
            context,
            section: _HomeNavSection.myDevices,
            icon: Icons.devices_rounded,
            label: '我的设备',
          ),
          const SizedBox(height: 4),
          _navItem(
            context,
            section: _HomeNavSection.recent,
            icon: Icons.history_rounded,
            label: '最近连接',
          ),
          const SizedBox(height: 4),
          _navItem(
            context,
            section: _HomeNavSection.fileTransfer,
            icon: Icons.folder_copy_outlined,
            label: '文件传输',
          ),
          const SizedBox(height: 4),
          if (!bind.isDisableSettings())
            _navItem(
              context,
              section: _HomeNavSection.settings,
              icon: Icons.settings_outlined,
              label: '设置',
              onTapOverride: () => DesktopTabPage.onAddSetting(),
            ),
          const Expanded(child: AdSidebar()),
          if (isMacOS && !isOutgoingOnly) ...[
            _buildSidebarPermissionPill(context, isDark),
            const SizedBox(height: 8),
          ],
          if (!isOutgoingOnly)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1F242E) : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: dividerColor),
              ),
              child: const OnlineStatusWidget(compact: true),
            ),
        ],
      ),
    );
  }

  Widget _navItem(
    BuildContext context, {
    required _HomeNavSection section,
    required IconData icon,
    required String label,
    VoidCallback? onTapOverride,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selected = _activeSection == section && onTapOverride == null;
    final primary = isDark ? const Color(0xFF60A5FA) : MyTheme.accent;
    final bg = selected
        ? primary.withOpacity(isDark ? 0.16 : 0.10)
        : Colors.transparent;
    final fg = selected
        ? primary
        : (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155));
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTapOverride ??
            () {
              if (_activeSection != section &&
                  section != _HomeNavSection.myDevices &&
                  section != _HomeNavSection.recent) {
                peerSearchTextController.clear();
                peerSearchText.value = '';
              }
              setState(() => _activeSection = section);
            },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarPermissionPill(BuildContext context, bool isDark) {
    final ready = _macPerms.readyToBeControlled;
    final color = ready ? const Color(0xFF16A34A) : const Color(0xFFD97706);
    final label =
        ready
            ? '被控权限已就绪'
            : _macPerms.serviceStopped
                ? '服务已停止'
                : '待配置权限 (${_macPerms.missingControlledCount})';
    return Material(
      color: color.withOpacity(isDark ? 0.14 : 0.10),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => showMacOSPermissionDialog(context).then((_) {
          _refreshMacOSPermissions();
        }),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              Icon(
                ready
                    ? Icons.verified_user_rounded
                    : Icons.warning_amber_rounded,
                size: 16,
                color: color,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 15, color: color),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent(
      BuildContext context, bool isDark, Color dividerColor) {
    switch (_activeSection) {
      case _HomeNavSection.myDevices:
        return _buildDevicesPage(
          context,
          title: '我的设备',
          subtitle: '已收藏和保存的常用远程设备，支持搜索与备注管理。',
          isFavorite: true,
          isDark: isDark,
          dividerColor: dividerColor,
        );
      case _HomeNavSection.recent:
        return _buildDevicesPage(
          context,
          title: '最近连接',
          subtitle: '按最近连接时间排序，一键重连或发起文件传输。',
          isFavorite: false,
          isDark: isDark,
          dividerColor: dividerColor,
        );
      case _HomeNavSection.fileTransfer:
        return const TransferCenterPage();
      case _HomeNavSection.settings:
      case _HomeNavSection.remoteControl:
        return _buildRemoteControlHome(context, isDark, dividerColor);
    }
  }

  Widget _buildRemoteControlHome(
      BuildContext context, bool isDark, Color dividerColor) {
    final isOutgoingOnly = bind.isOutgoingOnly();
    final helpCard = _buildHelpBanner(context, isDark, dividerColor);

    // The banner is a row of its own below the scrolling part, so it never covers a control, and
    // it gives way when the window is low.
    return LayoutBuilder(
      builder: (context, space) => Column(children: [
        Expanded(
            child: _buildRemoteControlPane(
                context, isDark, dividerColor, isOutgoingOnly, helpCard)),
        if (space.maxHeight >= 640)
          const AdBanner(margin: EdgeInsets.fromLTRB(24, 0, 24, 16)),
      ]),
    );
  }

  Widget _buildRemoteControlPane(BuildContext context, bool isDark,
      Color dividerColor, bool isOutgoingOnly, Widget? helpCard) {
    return HomeScrollPane(
      key: ValueKey('control'),
      header: [
        if (!isOutgoingOnly) buildPresetPasswordWarning(),
        if (helpCard != null) ...[
          helpCard,
          const SizedBox(height: 14),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final twoColumn = constraints.maxWidth >= 680 && !isOutgoingOnly;
            if (twoColumn) {
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _buildLocalHostCard(
                          context, isDark, dividerColor,
                          expandToFill: true),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: _buildRemoteConnectCard(
                          context, isDark, dividerColor,
                          expandToFill: true),
                    ),
                  ],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isOutgoingOnly) ...[
                  _buildLocalHostCard(context, isDark, dividerColor,
                      expandToFill: false),
                  const SizedBox(height: 14),
                ],
                _buildRemoteConnectCard(context, isDark, dividerColor,
                    expandToFill: false),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            const Text(
              '最近连接',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
            Text(
              '双击或点击连接按钮快速访问',
              style: TextStyle(
                fontSize: 12,
                color: isDark
                    ? const Color(0xFF94A3B8)
                    : const Color(0xFF64748B),
              ),
            ),
            const Spacer(),
            IconButton(
              tooltip: isMacOS ? '快速连接（⌘K）' : '快速连接（Ctrl+K）',
              icon: const Icon(Icons.bolt_rounded, size: 19),
              onPressed: _openQuickConnect,
            ),
            IconButton(
              tooltip: '本地连接历史',
              icon: const Icon(Icons.history_rounded, size: 19),
              onPressed: _showConnectionHistoryDialog,
            ),
            Obx(() => IconButton(
                  tooltip: peerCardUiType.value == PeerUiType.list
                      ? '切换为卡片视图'
                      : '切换为列表视图',
                  icon: Icon(
                    peerCardUiType.value == PeerUiType.list
                        ? Icons.grid_view_rounded
                        : Icons.view_list_rounded,
                    size: 18,
                  ),
                  onPressed: () {
                    final next = peerCardUiType.value == PeerUiType.list
                        ? PeerUiType.grid
                        : PeerUiType.list;
                    peerCardUiType.value = next;
                    bind.setLocalFlutterOption(
                      k: kOptionPeerCardUiType,
                      v: next.index.toString(),
                    );
                  },
                )),
            TextButton(
              onPressed: () =>
                  setState(() => _activeSection = _HomeNavSection.recent),
              child: const Text('查看全部', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        const SizedBox(height: 6),
      ],
      devices: Container(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF171A21) : const Color(0xFFFAFBFD),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: dividerColor),
        ),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: RecentPeersView(),
      ),
    );
  }

  Widget _buildLocalHostCard(
      BuildContext context, bool isDark, Color dividerColor,
      {bool expandToFill = true}) {
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final cardBg = isDark ? const Color(0xFF1B1F27) : Colors.white;
    final primary = isDark ? const Color(0xFF60A5FA) : MyTheme.accent;

    return Consumer<ServerModel>(
      builder: (context, model, _) {
        final showOneTime = model.approveMode != 'click' &&
            model.verificationMethod != kUsePermanentPassword;
        final rawId = model.serverId.text;
        final displayId = rawId.isEmpty ? '获取中...' : formatID(rawId);
        final rawPass = model.serverPasswd.text;
        final maskedPass = !showOneTime
            ? '仅固定密码/确认'
            : (rawPass.isEmpty ? '—' : (_showTempPassword ? rawPass : '••••••'));

        return Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: dividerColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    '允许他人控制本机',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  if (isMacOS)
                    InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => showMacOSPermissionDialog(context)
                          .then((_) => _refreshMacOSPermissions()),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: (_macPerms.readyToBeControlled
                                  ? const Color(0xFF16A34A)
                                  : const Color(0xFFD97706))
                              .withOpacity(0.12),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _macPerms.readyToBeControlled
                              ? '可被控制'
                              : _macPerms.serviceStopped
                                  ? '服务已停止'
                                  : '权限待开启',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: _macPerms.readyToBeControlled
                                ? const Color(0xFF16A34A)
                                : const Color(0xFFD97706),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text('本机设备 ID', style: TextStyle(fontSize: 12, color: muted)),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: SelectableText(
                      displayId,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        color: primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      minimumSize: const Size(0, 34),
                    ),
                    onPressed: rawId.isEmpty
                        ? null
                        : () => _copy(rawId, label: '已复制本机设备 ID'),
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: const Text('复制 ID', style: TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Divider(height: 1, color: dividerColor),
              const SizedBox(height: 12),
              Text('临时访问密码', style: TextStyle(fontSize: 12, color: muted)),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      maskedPass,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        letterSpacing: _showTempPassword ? 1.2 : 2.0,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  if (showOneTime) ...[
                    _compactIconBtn(
                      icon: _showTempPassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      tooltip: _showTempPassword ? '隐藏密码' : '查看密码',
                      onPressed: () => setState(
                          () => _showTempPassword = !_showTempPassword),
                    ),
                    _compactIconBtn(
                      icon: Icons.copy_rounded,
                      tooltip: '复制临时密码',
                      onPressed: rawPass.isEmpty
                          ? null
                          : () => _copy(rawPass, label: '已复制临时密码'),
                    ),
                    _compactIconBtn(
                      icon: Icons.share_outlined,
                      tooltip: '复制协助说明（不含密码）',
                      onPressed: rawId.isEmpty
                          ? null
                          : () => _copy(
                                '请打开 olbel Desk，输入设备 ID $displayId，点击连接。请联系我确认本次协助。',
                                label: '已复制协助说明，不含密码',
                              ),
                    ),
                    _compactIconBtn(
                      icon: Icons.refresh_rounded,
                      tooltip: '刷新临时密码',
                      onPressed: () => bind.mainUpdateTemporaryPassword(),
                    ),
                  ],
                  if (!bind.isDisableSettings())
                    _compactIconBtn(
                      icon: Icons.shield_outlined,
                      tooltip: '安全与密码设置',
                      onPressed: () => DesktopSettingPage.switch2page(
                          SettingsTabKey.safety),
                    ),
                ],
              ),
              if (expandToFill) const Spacer(),
              const SizedBox(height: 8),
              Obx(() {
                final ready = !svcStopped.value &&
                    stateGlobal.svcStatus.value == SvcStatus.ready;
                final connecting = !svcStopped.value &&
                    stateGlobal.svcStatus.value == SvcStatus.connecting;
                final dotColor = ready
                    ? const Color(0xFF16A34A)
                    : (connecting
                        ? const Color(0xFFD97706)
                        : const Color(0xFFDC2626));
                final statusText = svcStopped.value
                    ? '后台服务已停止'
                    : (ready
                        ? '已连接中转服务器 · 就绪'
                        : (connecting ? '正在连接服务器...' : '服务器未就绪，请检查网络'));
                return Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                          color: dotColor, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        statusText,
                        style: TextStyle(fontSize: 12, color: muted),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                );
              }),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRemoteConnectCard(
      BuildContext context, bool isDark, Color dividerColor,
      {bool expandToFill = true}) {
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final cardBg = isDark ? const Color(0xFF1B1F27) : Colors.white;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                '控制远程设备',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              Text(
                '支持粘贴带空格的 ID',
                style: TextStyle(fontSize: 11.5, color: muted),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text('远程设备 ID', style: TextStyle(fontSize: 12, color: muted)),
          const SizedBox(height: 6),
          RawAutocomplete<Peer>(
            optionsBuilder: (TextEditingValue textEditingValue) {
              if (textEditingValue.text.trim().isEmpty) {
                _autocompleteOpts = const Iterable<Peer>.empty();
                return _autocompleteOpts;
              }
              final textWithoutSpaces =
                  textEditingValue.text.replaceAll(RegExp(r'[\s\-]'), '');
              final query = textWithoutSpaces.toLowerCase();
              _autocompleteOpts = _allPeersLoader.peers
                  .where((peer) =>
                      peer.id.toLowerCase().contains(query) ||
                      peer.username.toLowerCase().contains(query) ||
                      peer.hostname.toLowerCase().contains(query) ||
                      peer.alias.toLowerCase().contains(query) ||
                      peer.note.toLowerCase().contains(query))
                  .toList();
              _allPeersLoader.queryOnlines(_autocompleteOpts);
              return _autocompleteOpts;
            },
            focusNode: _idFocusNode,
            textEditingController: _idEditingController,
            fieldViewBuilder: (context, controller, focusNode, _) {
              updateTextAndPreserveSelection(controller, _idController.text);
              return TextField(
                controller: controller,
                focusNode: focusNode,
                autocorrect: false,
                enableSuggestions: false,
                selectAllOnFocus: isDesktop ? false : null,
                keyboardType: TextInputType.visiblePassword,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
                decoration: InputDecoration(
                  hintText: '输入远程设备 ID',
                  hintStyle: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w400,
                    color: muted.withOpacity(0.75),
                  ),
                  filled: true,
                  fillColor:
                      isDark ? const Color(0xFF13161C) : const Color(0xFFF8FAFC),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: dividerColor),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: dividerColor),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: isDark ? const Color(0xFF3B82F6) : MyTheme.accent,
                      width: 1.5,
                    ),
                  ),
                  suffixIcon: controller.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空',
                          icon: Icon(Icons.close_rounded,
                              size: 18, color: muted),
                          onPressed: () {
                            setState(() {
                              _idController.id = '';
                              controller.clear();
                            });
                          },
                        ),
                ),
                inputFormatters: [
                  TextInputFormatter.withFunction((oldValue, newValue) {
                    final cleaned = newValue.text.replaceAll(RegExp(r'\-'), '');
                    return newValue.copyWith(
                      text: cleaned,
                      selection: TextSelection.collapsed(
                        offset: newValue.selection.extentOffset
                            .clamp(0, cleaned.length),
                      ),
                    );
                  }),
                  IDTextInputFormatter(),
                ],
                onChanged: (v) {
                  setState(() => _idController.id = v);
                },
                onSubmitted: (_) => _connectRemote(),
              );
            },
            onSelected: (option) {
              setState(() {
                _idController.id = option.id;
                FocusScope.of(context).unfocus();
              });
            },
            optionsViewBuilder: (context, onSelected, options) {
              final list = _autocompleteOpts.toList();
              final maxHeight = (list.length * 52.0).clamp(0.0, 210.0);
              return Align(
                alignment: Alignment.topLeft,
                child: Material(
                  elevation: 6,
                  borderRadius: BorderRadius.circular(10),
                  color: isDark ? const Color(0xFF1F242E) : Colors.white,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: maxHeight,
                      maxWidth: 420,
                    ),
                    child: ListView(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      shrinkWrap: true,
                      children: list
                          .map((peer) => AutocompletePeerTile(
                                onSelect: () => onSelected(peer),
                                peer: peer,
                              ))
                          .toList(),
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: SizedBox(
                  height: 44,
                  child: ElevatedButton.icon(
                    onPressed: _connectRemote,
                    icon: const Icon(Icons.desktop_mac_rounded, size: 18),
                    label: const Text(
                      '远程控制',
                      style:
                          TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: SizedBox(
                  height: 44,
                  child: OutlinedButton.icon(
                    onPressed: () => _connectRemote(isFileTransfer: true),
                    icon: const Icon(Icons.folder_copy_outlined, size: 17),
                    label: const Text(
                      '文件传输',
                      style: TextStyle(fontSize: 13.5),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _buildMoreConnectMenu(context, isDark, dividerColor),
            ],
          ),
          if (expandToFill) const Spacer(),
          const SizedBox(height: 10),
          Text(
            '回车键直接连接 · 终端、TCP 隧道、摄像头等低频功能已收纳至右侧「⋯」',
            style: TextStyle(fontSize: 11.5, color: muted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildMoreConnectMenu(
      BuildContext context, bool isDark, Color dividerColor) {
    return Builder(
      builder: (btnCtx) => SizedBox(
        height: 44,
        width: 44,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.zero,
            side: BorderSide(color: dividerColor),
          ),
          onPressed: () async {
            final box = btnCtx.findRenderObject() as RenderBox?;
            final pos = box != null
                ? box.localToGlobal(Offset(0, box.size.height + 4))
                : Offset.zero;
            await mod_menu.showMenu(
              context: btnCtx,
              position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
              elevation: 8,
              items: <MenuEntryBase<String>>[
                if (!isTerminalMenuHidden())
                  MenuEntryButton<String>(
                    childBuilder: (style) => Text('远程终端', style: style),
                    proc: () => _connectRemote(isTerminal: true),
                    padding: EdgeInsets.symmetric(
                        horizontal: kDesktopMenuPadding.left),
                    dismissOnClicked: true,
                  ),
                if (isDesktop && !isTcpTunnelingMenuHidden())
                  MenuEntryButton<String>(
                    childBuilder: (style) => Text('TCP 隧道', style: style),
                    proc: () => _connectRemote(isTcpTunneling: true),
                    padding: EdgeInsets.symmetric(
                        horizontal: kDesktopMenuPadding.left),
                    dismissOnClicked: true,
                  ),
                if (!isViewCameraMenuHidden())
                  MenuEntryButton<String>(
                    childBuilder: (style) => Text('查看摄像头', style: style),
                    proc: () => _connectRemote(isViewCamera: true),
                    padding: EdgeInsets.symmetric(
                        horizontal: kDesktopMenuPadding.left),
                    dismissOnClicked: true,
                  ),
                MenuEntryDivider<String>(),
                MenuEntryButton<String>(
                  childBuilder: (style) => Text('请求对方批准后连接', style: style),
                  proc: () => _connectRemote(loginMethod: 'request-approval'),
                  padding: EdgeInsets.symmetric(
                      horizontal: kDesktopMenuPadding.left),
                  dismissOnClicked: true,
                ),
              ]
                  .map((e) => e.build(
                        btnCtx,
                        const MenuConfig(
                          commonColor: CustomPopupMenuTheme.commonColor,
                          height: CustomPopupMenuTheme.height,
                          dividerHeight: CustomPopupMenuTheme.dividerHeight,
                        ),
                      ))
                  .expand((i) => i)
                  .toList(),
            );
          },
          child: const Tooltip(
            message: '更多操作（终端 / TCP 隧道 / 摄像头）',
            child: Icon(Icons.more_horiz_rounded, size: 20),
          ),
        ),
      ),
    );
  }

  String? _selectedGroup;
  PeerOnlineState? _statusFilter;

  Future<void> _organizeDevices() async {
    // Both lists are loaded only once their page was open.
    final favorites = (await bind.mainGetFav()).toSet();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => DeviceOrganizer(
        peers: {
          for (final p in [
            ...gFFI.recentPeersModel.peers,
            ...gFFI.favoritePeersModel.peers
          ])
            p.id: p
        }.values.toList(),
        favorites: favorites,
      ),
    );
    if (mounted) setState(() {});
  }

  bool _matchesDevice(Peer peer) =>
      (_selectedGroup == null ||
          DeviceBook.instance.groupOf(peer.id) == _selectedGroup) &&
      (_statusFilter == null || peer.onlineState == _statusFilter);

  Widget _deviceFilters(bool favorite) {
    final names = DeviceBook.instance.names;
    // Its last device may have left the group since.
    if (_selectedGroup != '' && !names.contains(_selectedGroup)) {
      _selectedGroup = null;
    }
    const states = {
      PeerOnlineState.online: '在线',
      PeerOnlineState.offline: '离线',
      PeerOnlineState.unknown: '状态未知',
    };
    return Wrap(spacing: 16, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(width: 136, child: DropdownButton<String>(
        isExpanded: true,
        value: _selectedGroup,
        hint: const Text('全部分组'),
        items: [
          const DropdownMenuItem<String>(value: null, child: Text('全部分组')),
          const DropdownMenuItem(value: '', child: Text('未分组')),
          for (final name in names)
            DropdownMenuItem(value: name, child: Text(name, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (value) => setState(() => _selectedGroup = value),
      )),
      DropdownButton<PeerOnlineState>(
        value: _statusFilter,
        hint: const Text('全部状态'),
        items: [
          const DropdownMenuItem<PeerOnlineState>(value: null, child: Text('全部状态')),
          for (final state in states.entries)
            DropdownMenuItem(value: state.key, child: Text(state.value)),
        ],
        onChanged: (value) {
          setState(() => _statusFilter = value);
          final peers = favorite ? gFFI.favoritePeersModel : gFFI.recentPeersModel;
          if (value != null && peers.peers.isNotEmpty) {
            bind.queryOnlines(ids: peers.peers.map((p) => p.id).toList());
          }
        },
      ),
      TextButton.icon(onPressed: _organizeDevices,
        icon: const Icon(Icons.folder_outlined, size: 17), label: const Text('批量管理、导入导出')),
    ]);
  }

  Widget _buildDevicesPage(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool isFavorite,
    required bool isDark,
    required Color dividerColor,
  }) {
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return HomeScrollPane(
      key: ValueKey(isFavorite ? 'favorite' : 'recent'),
      header: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 3),
                  Text(subtitle, style: TextStyle(fontSize: 12.5, color: muted)),
                ],
              ),
            ),
            IconButton(
              tooltip: isMacOS ? '快速连接（⌘K）' : '快速连接（Ctrl+K）',
              icon: const Icon(Icons.bolt_rounded, size: 19),
              onPressed: _openQuickConnect,
            ),
            if (!isFavorite)
              IconButton(
                tooltip: '本地连接历史',
                icon: const Icon(Icons.history_rounded, size: 19),
                onPressed: _showConnectionHistoryDialog,
              ),
            Obx(() => IconButton(
                  tooltip: peerCardUiType.value == PeerUiType.list
                      ? '切换为卡片视图'
                      : '切换为列表视图',
                  icon: Icon(
                    peerCardUiType.value == PeerUiType.list
                        ? Icons.grid_view_rounded
                        : Icons.view_list_rounded,
                    size: 19,
                  ),
                  onPressed: () {
                    final next = peerCardUiType.value == PeerUiType.list
                        ? PeerUiType.grid
                        : PeerUiType.list;
                    peerCardUiType.value = next;
                    bind.setLocalFlutterOption(
                      k: kOptionPeerCardUiType,
                      v: next.index.toString(),
                    );
                  },
                )),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: TextField(
                controller: _searchController,
                decoration: InputDecoration(
                  hintText: '搜索 ID、名称、备注、分组',
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  suffixIcon: peerSearchText.value.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded, size: 16),
                          onPressed: () {
                            _searchController.clear();
                            peerSearchTextController.clear();
                            peerSearchText.value = '';
                            setState(() {});
                          },
                        ),
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 10),
                ),
                onChanged: (v) {
                  peerSearchTextController.text = v;
                  peerSearchText.value = v;
                  setState(() {});
                },
              ),
            ),
          ],
        ),
        Obx(() {
          DeviceBook.instance.revision.value;
          return _deviceFilters(isFavorite);
        }),
        const SizedBox(height: 14),
      ],
      devices: Container(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF171A21) : const Color(0xFFFAFBFD),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: dividerColor),
        ),
        padding: const EdgeInsets.all(10),
        child: isFavorite
            ? FavoritePeersView(filter: _matchesDevice)
            : RecentPeersView(filter: _matchesDevice),
      ),
    );
  }

  Widget _buildFileTransferLauncher(
      BuildContext context, bool isDark, Color dividerColor) {
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final cardBg = isDark ? const Color(0xFF1B1F27) : Colors.white;
    return HomeScrollPane(
      key: ValueKey('transfer'),
      header: [
        const Text(
          '文件传输',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 3),
        Text(
          '无需开启完整远程桌面画面，直接向对方设备高速安全收发文件。',
          style: TextStyle(fontSize: 12.5, color: muted),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: dividerColor),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ftIdController,
                  selectAllOnFocus: isDesktop ? false : null,
                  inputFormatters: [IDTextInputFormatter()],
                  decoration: const InputDecoration(
                    hintText: '输入目标设备 ID（支持粘贴带空格）',
                    prefixIcon: Icon(Icons.folder_open_rounded, size: 18),
                    contentPadding: EdgeInsets.symmetric(
                        horizontal: 12, vertical: 13),
                  ),
                  onSubmitted: (_) {
                    final id = _ftIdController.id;
                    if (id.isNotEmpty) {
                      connect(context, id, isFileTransfer: true);
                    }
                  },
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                height: 42,
                child: ElevatedButton.icon(
                  onPressed: () {
                    final id = _ftIdController.id;
                    if (id.isEmpty) {
                      showToast('请先输入目标设备 ID');
                      return;
                    }
                    connect(context, id, isFileTransfer: true);
                  },
                  icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: const Text('打开文件传输'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Row(children: [
          const Text(
            '从最近连接快速选择',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          TextButton.icon(
              onPressed: () => showTransferHistory(context),
              icon: const Icon(Icons.history_rounded, size: 17),
              label: const Text('传输历史')),
        ]),
        const SizedBox(height: 8),
      ],
      devices: Container(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF171A21) : const Color(0xFFFAFBFD),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: dividerColor),
        ),
        padding: const EdgeInsets.all(10),
        child: RecentPeersView(defaultFileTransfer: true),
      ),
    );
  }

  void _onUpdateChanged() {
    if (mounted) setState(() {});
  }

  Widget? _buildHelpBanner(
      BuildContext context, bool isDark, Color dividerColor) {
    if (systemError.isNotEmpty) {
      return _inlineBanner(
        icon: Icons.error_outline_rounded,
        color: const Color(0xFFDC2626),
        title: '系统异常',
        message: systemError,
      );
    }
    if (isMacOS && !bind.isOutgoingOnly()) {
      if (_macPerms.serviceStopped) {
        return _inlineBanner(
          icon: Icons.power_settings_new_rounded,
          color: const Color(0xFFD97706),
          title: '后台服务已停止',
          message: '其他设备暂时无法连接本机，请重新启动后台服务。',
          actionLabel: '启动服务',
          onAction: () async {
            await start_service(true);
            await _refreshMacOSPermissions();
          },
        );
      }
      if (!_macPerms.readyToBeControlled) {
        final missing = <String>[];
        if (!_macPerms.screenRecording) missing.add('屏幕录制');
        if (!_macPerms.accessibility) missing.add('辅助功能');
        return _inlineBanner(
          icon: Icons.warning_amber_rounded,
          color: const Color(0xFFD97706),
          title: '本机尚有未开启的被控权限',
          message: '缺少 ${missing.join('、')} 权限，其他人暂时无法正常查看或控制本机。',
          actionLabel: '打开权限检测',
          onAction: () => showMacOSPermissionDialog(context)
              .then((_) => _refreshMacOSPermissions()),
        );
      }
    }
    if (isWindows && !bind.isDisableInstallation() && !bind.mainIsInstalled()) {
      return _inlineBanner(
        icon: Icons.download_rounded,
        color: MyTheme.accent,
        title: '建议安装到系统',
        message: translate('install_tip'),
        actionLabel: translate('Install'),
        onAction: () async {
          await rustDeskWinManager.closeAllSubWindows();
          bind.mainGotoInstall();
        },
      );
    }
    final update = UpdateModel.instance;
    if (update.remind) {
      return _inlineBanner(
        icon: Icons.system_update_alt_rounded,
        color: MyTheme.accent,
        title: '有新版本 ${update.version}',
        message: '可在关于页查看更新说明并下载。',
        actionLabel: '查看',
        onAction: () => DesktopTabPage.onAddSetting(
            initialPage: SettingsTabKey.about),
        onDismiss: () => update.later().then((_) {
          if (mounted) setState(() {});
        }),
      );
    }
    return null;
  }

  Widget _inlineBanner({
    required IconData icon,
    required Color color,
    required String title,
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
    VoidCallback? onDismiss,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withOpacity(isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.32)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$title：$message',
              style: TextStyle(
                fontSize: 12.5,
                color: isDark ? Colors.white.withOpacity(0.9) : MyTheme.ink,
              ),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 12),
            SizedBox(
              height: 30,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  textStyle: const TextStyle(fontSize: 12),
                ),
                onPressed: onAction,
                child: Text(actionLabel),
              ),
            ),
          ],
          if (onDismiss != null)
            TextButton(onPressed: onDismiss, child: const Text('稍后提醒')),
        ],
      ),
    );
  }

  Widget _compactIconBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 17),
      splashRadius: 16,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
    );
  }

  void _copy(String text, {String? label}) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(label ?? translate('Copied'));
  }

  void _connectRemote({
    bool isFileTransfer = false,
    bool isViewCamera = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
    String loginMethod = '',
  }) {
    final id = _idController.id;
    if (id.isEmpty) {
      showToast('请输入远程设备 ID');
      _idFocusNode.requestFocus();
      return;
    }
    connect(
      context,
      id,
      loginMethod: loginMethod,
      isFileTransfer: isFileTransfer,
      isViewCamera: isViewCamera,
      isTerminal: isTerminal,
      isTcpTunneling: isTcpTunneling,
    );
  }

  // Incoming-only mode preserves the compact single-column layout.
  Widget _buildIncomingOnlyPane(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor = isDark ? const Color(0xFF2B313D) : MyTheme.line;
    return ChangeNotifierProvider.value(
      value: gFFI.serverModel,
      child: Container(
        width: 300,
        color: Theme.of(context).colorScheme.background,
        child: SingleChildScrollView(
          controller: _leftPaneScrollController,
          child: Column(
            key: _childKey,
            children: [
              buildPresetPasswordWarning(),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                child: _buildLocalHostCard(context, isDark, dividerColor,
                    expandToFill: false),
              ),
              if (isMacOS && !_macPerms.readyToBeControlled)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: _inlineBanner(
                    icon: Icons.warning_amber_rounded,
                    color: const Color(0xFFD97706),
                    title: '待配置权限',
                    message: '请开启屏幕录制和辅助功能权限。',
                    actionLabel: '检测',
                    onAction: () => showMacOSPermissionDialog(context)
                        .then((_) => _refreshMacOSPermissions()),
                  ),
                ),
              const Divider(),
              OnlineStatusWidget(
                onSvcStatusChanged: () {
                  if (isInHomePage()) {
                    Future.delayed(const Duration(milliseconds: 300), () {
                      if (mounted) _updateWindowSize();
                    });
                  }
                },
              ).marginOnly(bottom: 6, right: 6),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton(
                  onPressed: () {
                    SystemNavigator.pop();
                    if (isWindows) {
                      exit(0);
                    }
                  },
                  child: Text(translate('Quit')),
                ),
              ).marginAll(14),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _refreshMacOSPermissions() async {
    if (!isMacOS || !mounted) return;
    final next =
        MacOSPermissionSnapshot.readSync(serviceStopped: svcStopped.value);
    if (next.screenRecording != _macPerms.screenRecording ||
        next.accessibility != _macPerms.accessibility ||
        next.inputMonitoring != _macPerms.inputMonitoring ||
        next.daemonInstalled != _macPerms.daemonInstalled ||
        next.serviceStopped != _macPerms.serviceStopped) {
      setState(() => _macPerms = next);
    }
  }

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    final savedUiType =
        bind.getLocalFlutterOption(k: kOptionPeerCardUiType);
    if (savedUiType.isNotEmpty) {
      final idx = int.tryParse(savedUiType);
      if (idx != null && idx >= 0 && idx < PeerUiType.values.length) {
        peerCardUiType.value = PeerUiType.values[idx];
      }
    }
    _idFocusNode.addListener(() {
      if (_idFocusNode.hasFocus && _allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }
    });
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (mounted && lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    Get.put<IDTextEditingController>(_idController);

    _updateTimer = periodic_immediate(const Duration(seconds: 1), () async {
      await gFFI.serverModel.fetchID();
      if (!mounted) return;
      final error = await bind.mainGetError();
      if (!mounted) return;
      if (systemError != error) {
        systemError = error;
        setState(() {});
      }
      final v = await mainGetBoolOption(kOptionStopService);
      if (!mounted) return;
      if (v != svcStopped.value) {
        svcStopped.value = v;
        setState(() {});
      }
      // These checks block for some 20 ms. The window getting the focus checks at once.
      if (isMacOS && _permissionTicks++ % 5 == 0) {
        await _refreshMacOSPermissions();
      }
    });
    UpdateModel.instance.addListener(_onUpdateChanged);
    Get.put<RxBool>(svcStopped, tag: 'stop-service');
    rustDeskWinManager.registerActiveWindowListener(onActiveWindowChanged);
    windowManager.addListener(this);

    screenToMap(window_size.Screen screen) => {
          'frame': {
            'l': screen.frame.left,
            't': screen.frame.top,
            'r': screen.frame.right,
            'b': screen.frame.bottom,
          },
          'visibleFrame': {
            'l': screen.visibleFrame.left,
            't': screen.visibleFrame.top,
            'r': screen.visibleFrame.right,
            'b': screen.visibleFrame.bottom,
          },
          'scaleFactor': screen.scaleFactor,
        };

    bool isChattyMethod(String methodName) {
      switch (methodName) {
        case kWindowBumpMouse:
          return true;
      }
      return false;
    }

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      if (!isChattyMethod(call.method)) {
        debugPrint("[Main] call ${call.method} from window $fromWindowId");
      }
      if (call.method == kWindowMainWindowOnTop) {
        windowOnTop(null);
      } else if (call.method == kWindowRefreshCurrentUser) {
        gFFI.userModel.refreshCurrentUser();
      } else if (call.method == kWindowGetScreenList) {
        return jsonEncode(
            (await window_size.getScreenList()).map(screenToMap).toList());
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      } else if (call.method == kWindowEventShow) {
        await rustDeskWinManager.registerActiveWindow(call.arguments["id"]);
      } else if (call.method == kWindowEventHide) {
        await rustDeskWinManager.unregisterActiveWindow(call.arguments['id']);
      } else if (call.method == kWindowConnect) {
        await connectMainDesktop(
          call.arguments['id'],
          isFileTransfer: call.arguments['isFileTransfer'],
          isViewCamera: call.arguments['isViewCamera'],
          isTerminal: call.arguments['isTerminal'],
          isTcpTunneling: call.arguments['isTcpTunneling'],
          isRDP: call.arguments['isRDP'],
          password: call.arguments['password'],
          forceRelay: call.arguments['forceRelay'],
          connToken: call.arguments['connToken'],
          loginMethod: call.arguments['loginMethod'] ?? '',
        );
      } else if (call.method == kWindowEventMcpControlTakenOver) {
        final args = call.arguments;
        if (args is Map &&
            args['session_id'] is String &&
            args['grant_id'] is String) {
          await McpServerManager.instance
              .onControlTakenOver(args['session_id'], args['grant_id']);
        } else {
          debugPrint(
              'Invalid MCP takeover arguments: expected session and grant IDs.');
        }
      } else if (call.method == kWindowBumpMouse) {
        return RdPlatformChannel.instance
            .bumpMouse(dx: call.arguments['dx'], dy: call.arguments['dy']);
      } else if (call.method == kWindowEventMoveTabToNewWindow) {
        final args = call.arguments.split(',');
        int? windowId;
        try {
          windowId = int.parse(args[0]);
        } catch (e) {
          debugPrint("Failed to parse window id '${call.arguments}': $e");
        }
        WindowType? windowType;
        try {
          windowType = WindowType.values.byName(args[3]);
        } catch (e) {
          debugPrint("Failed to parse window type '${call.arguments}': $e");
        }
        if (windowId != null && windowType != null) {
          await rustDeskWinManager.moveTabToNewWindow(
              windowId, args[1], args[2], windowType);
        }
      } else if (call.method == kWindowEventOpenMonitorSession) {
        final args = jsonDecode(call.arguments);
        final windowId = args['window_id'] as int;
        final peerId = args['peer_id'] as String;
        final display = args['display'] as int;
        final displayCount = args['display_count'] as int;
        final windowType = args['window_type'] as int;
        final screenRect = parseParamScreenRect(args);
        await rustDeskWinManager.openMonitorSession(
            windowId, peerId, display, displayCount, screenRect, windowType);
      } else if (call.method == kWindowEventRemoteWindowCoords) {
        final windowId = int.tryParse(call.arguments);
        if (windowId != null) {
          return jsonEncode(
              await rustDeskWinManager.getOtherRemoteWindowCoords(windowId));
        }
      }
    });
    _uniLinksSubscription = listenUniLinks();

    if (bind.isIncomingOnly()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _updateWindowSize();
      });
    }
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !bind.isIncomingOnly()) {
        _checkRecoverableSessions();
      }
    });
  }

  _updateWindowSize() {
    RenderObject? renderObject = _childKey.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      if (size != imcomingOnlyHomeSize) {
        imcomingOnlyHomeSize = size;
        windowManager.setSize(getIncomingOnlyHomeSize());
      }
    }
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  @override
  void onWindowFocus() {
    super.onWindowFocus();
    if (isMacOS) {
      _refreshMacOSPermissions();
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    UpdateModel.instance.removeListener(_onUpdateChanged);
    _allPeersLoader.clear();
    _idFocusNode.dispose();
    _idController.dispose();
    _idEditingController.dispose();
    _ftIdController.dispose();
    _searchController.dispose();
    _leftPaneScrollController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    _uniLinksSubscription?.cancel();
    Get.delete<RxBool>(tag: 'stop-service');
    _updateTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
      if (isMacOS) {
        _refreshMacOSPermissions();
      }
    }
  }
}

void setPasswordDialog({VoidCallback? notEmptyCallback}) async {
  final p0 = TextEditingController(text: "");
  final p1 = TextEditingController(text: "");
  var errMsg0 = "";
  var errMsg1 = "";
  final localPasswordSet =
      (await bind.mainGetCommon(key: "local-permanent-password-set")) == "true";
  final permanentPasswordSet =
      (await bind.mainGetCommon(key: "permanent-password-set")) == "true";
  final presetPassword = permanentPasswordSet && !localPasswordSet;
  var canSubmit = false;
  final RxString rxPass = "".obs;
  final rules = [
    DigitValidationRule(),
    UppercaseValidationRule(),
    LowercaseValidationRule(),
    MinCharactersValidationRule(8),
  ];
  final maxLength = bind.mainMaxEncryptLen();
  final statusTip = localPasswordSet
      ? translate('password-hidden-tip')
      : (presetPassword ? translate('preset-password-in-use-tip') : '');
  final showStatusTipOnMobile =
      statusTip.isNotEmpty && !isDesktop && !isWebDesktop;

  gFFI.dialogManager.show((setState, close, context) {
    updateCanSubmit() {
      canSubmit = p0.text.trim().isNotEmpty || p1.text.trim().isNotEmpty;
    }

    submit() async {
      if (!canSubmit) {
        return;
      }
      setState(() {
        errMsg0 = "";
        errMsg1 = "";
      });
      final pass = p0.text.trim();
      if (pass.isNotEmpty) {
        final Iterable violations = rules.where((r) => !r.validate(pass));
        if (violations.isNotEmpty) {
          setState(() {
            errMsg0 =
                '${translate('Prompt')}: ${violations.map((r) => r.name).join(', ')}';
          });
          return;
        }
      }
      if (p1.text.trim() != pass) {
        setState(() {
          errMsg1 =
              '${translate('Prompt')}: ${translate("The confirmation is not identical.")}';
        });
        return;
      }
      final ok = await bind.mainSetPermanentPasswordWithResult(password: pass);
      if (!ok) {
        setState(() {
          errMsg0 = '${translate('Prompt')}: ${translate("Failed")}';
        });
        return;
      }
      if (pass.isNotEmpty) {
        notEmptyCallback?.call();
      }
      close();
    }

    return CustomAlertDialog(
      title: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.key, color: MyTheme.accent),
          Text(translate("Set Password")).paddingOnly(left: 10),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 500),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(height: showStatusTipOnMobile ? 0.0 : 6.0),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    obscureText: true,
                    decoration: InputDecoration(
                        labelText: translate('Password'),
                        errorText: errMsg0.isNotEmpty ? errMsg0 : null),
                    controller: p0,
                    autofocus: true,
                    onChanged: (value) {
                      rxPass.value = value.trim();
                      setState(() {
                        errMsg0 = '';
                        updateCanSubmit();
                      });
                    },
                    maxLength: maxLength,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(child: PasswordStrengthIndicator(password: rxPass)),
              ],
            ).marginOnly(top: 2, bottom: showStatusTipOnMobile ? 2 : 8),
            SizedBox(height: showStatusTipOnMobile ? 0.0 : 8.0),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    obscureText: true,
                    decoration: InputDecoration(
                        labelText: translate('Confirmation'),
                        errorText: errMsg1.isNotEmpty ? errMsg1 : null),
                    controller: p1,
                    onChanged: (value) {
                      setState(() {
                        errMsg1 = '';
                        updateCanSubmit();
                      });
                    },
                    maxLength: maxLength,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ),
            if (statusTip.isNotEmpty)
              Row(
                children: [
                  const Icon(Icons.info, color: Colors.amber, size: 18)
                      .marginOnly(right: 6),
                  Expanded(
                      child: Text(
                    statusTip,
                    style: const TextStyle(fontSize: 13, height: 1.1),
                  ))
                ],
              ).marginOnly(top: 6, bottom: 2),
            SizedBox(height: showStatusTipOnMobile ? 0.0 : 8.0),
            Obx(() => Wrap(
                  runSpacing: showStatusTipOnMobile ? 2.0 : 8.0,
                  spacing: 4,
                  children: rules.map((e) {
                    var checked = e.validate(rxPass.value.trim());
                    return Chip(
                        label: Text(
                          e.name,
                          style: TextStyle(
                              color: checked
                                  ? const Color(0xFF0A9471)
                                  : const Color.fromARGB(255, 198, 86, 157)),
                        ),
                        backgroundColor: checked
                            ? const Color(0xFFD0F7ED)
                            : const Color.fromARGB(255, 247, 205, 232));
                  }).toList(),
                ))
          ],
        ),
      ),
      actions: (() {
        final cancelButton = dialogButton(
          "Cancel",
          icon: const Icon(Icons.close_rounded),
          onPressed: close,
          isOutline: true,
        );
        final removeButton = dialogButton(
          "Remove",
          icon: const Icon(Icons.delete_outline_rounded),
          onPressed: () async {
            setState(() {
              errMsg0 = "";
              errMsg1 = "";
            });
            final ok =
                await bind.mainSetPermanentPasswordWithResult(password: "");
            if (!ok) {
              setState(() {
                errMsg0 = '${translate('Prompt')}: ${translate("Failed")}';
              });
              return;
            }
            close();
          },
          buttonStyle: const ButtonStyle(
              backgroundColor: MaterialStatePropertyAll(Colors.red)),
        );
        final okButton = dialogButton(
          "OK",
          icon: const Icon(Icons.done_rounded),
          onPressed: canSubmit ? submit : null,
        );
        if (!isDesktop && !isWebDesktop && localPasswordSet) {
          return [
            Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    cancelButton,
                    const SizedBox(width: 4),
                    removeButton,
                    const SizedBox(width: 4),
                    okButton,
                  ],
                ),
              ),
            ),
          ];
        }
        return [
          cancelButton,
          if (localPasswordSet) removeButton,
          okButton,
        ];
      })(),
      onSubmit: canSubmit ? submit : null,
      onCancel: close,
    );
  });
}
