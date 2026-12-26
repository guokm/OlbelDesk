import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:url_launcher/url_launcher_string.dart';

enum UpdateStep {
  idle,
  checking,
  latest,
  available,
  downloading,
  verifying,
  opened,
  error
}

/// What src/brand_update.rs reports. It does the checking, downloading and verifying; this only
/// shows it and passes on the user's clicks.
class UpdateModel extends ChangeNotifier {
  static final instance = UpdateModel();
  static const _event = 'olbel_update';
  static const _snoozeKey = 'olbel-update-snooze';
  static const _checkedKey = 'olbel-update-checked';
  static const snooze = Duration(days: 1);

  String current = '';

  /// Whether this build knows a trusted source.
  bool configured = false;
  UpdateStep step = UpdateStep.idle;
  String version = '';
  String publishedAt = '';
  String notes = '';
  int? size;
  int received = 0;
  String error = '';
  DateTime? checkedAt;
  DateTime? snoozedUntil;

  Future<void> init() async {
    platformFFI.registerEventHandler(
        _event, _event, (evt) async => handle(evt));
    final release =
        jsonDecode(await bind.mainGetCommon(key: 'olbel-release')) as Map;
    current = release['version'];
    configured = release['can_update'];
    checkedAt = DateTime.tryParse(bind.mainGetLocalOption(key: _checkedKey));
    snoozedUntil = DateTime.tryParse(bind.mainGetLocalOption(key: _snoozeKey));
    notifyListeners();
    // At most once a day, and only ever to tell the user.
    final last = checkedAt;
    if (configured &&
        (last == null ||
            DateTime.now().difference(last).abs() > const Duration(days: 1))) {
      check();
    }
  }

  bool get busy => const {
        UpdateStep.checking,
        UpdateStep.downloading,
        UpdateStep.verifying
      }.contains(step);

  /// Whether to mention it outside of the about page.
  bool get remind =>
      step == UpdateStep.available &&
      (snoozedUntil == null || DateTime.now().isAfter(snoozedUntil!));

  void check() => _run('check', UpdateStep.checking);
  void download() => _run('download', UpdateStep.downloading);
  void cancel() => bind.mainSetCommon(key: 'olbel-update', value: 'cancel');

  void _run(String command, UpdateStep next) {
    if (busy || !configured) return;
    step = next;
    received = 0;
    error = '';
    notifyListeners();
    bind.mainSetCommon(key: 'olbel-update', value: command);
  }

  Future<void> later() async {
    snoozedUntil = DateTime.now().add(snooze);
    notifyListeners();
    await bind.mainSetLocalOption(
        key: _snoozeKey, value: snoozedUntil!.toIso8601String());
  }

  void handle(Map<String, dynamic> evt) {
    switch (evt['state']) {
      case 'latest' || 'available':
        step = evt['state'] == 'latest'
            ? UpdateStep.latest
            : UpdateStep.available;
        version = '${evt['version']}';
        publishedAt = '${evt['published_at']}';
        notes = '${evt['notes'] ?? ''}';
        size = evt['size'] is int ? evt['size'] : null;
        checkedAt = DateTime.now();
        bind.mainSetLocalOption(
            key: _checkedKey, value: checkedAt!.toIso8601String());
      case 'downloading':
        step = UpdateStep.downloading;
        received = evt['received'];
      case 'verifying':
        step = UpdateStep.verifying;
      case 'opened':
        step = UpdateStep.opened;
      case 'cancelled':
        step = UpdateStep.available;
      case 'unconfigured':
        step = UpdateStep.idle;
      case 'error':
        step = UpdateStep.error;
        error = '${evt['error']}';
    }
    notifyListeners();
  }
}

/// Versions and updates, for the about page.
class UpdateCard extends StatelessWidget {
  final UpdateModel? model;
  const UpdateCard({super.key, this.model});

  @override
  Widget build(BuildContext context) {
    final m = model ?? UpdateModel.instance;
    return ListenableBuilder(listenable: m, builder: (c, _) => _card(c, m));
  }

  Widget _card(BuildContext context, UpdateModel m) {
    final muted = TextStyle(fontSize: 12, color: Theme.of(context).hintColor);
    final known = m.version.isNotEmpty;
    final status = switch (m.step) {
      _ when !m.configured => '这个版本没有配置更新源，请从官网获取新版本。',
      UpdateStep.idle => '还没有检查过。',
      UpdateStep.checking => '正在检查…',
      UpdateStep.latest => '已经是最新版本。',
      UpdateStep.available => '有新版本 ${m.version}。',
      UpdateStep.downloading => m.size == null
          ? '正在下载…'
          : '正在下载 ${(m.received * 100 / m.size!).clamp(0, 100).toStringAsFixed(0)}%'
              '（${readableFileSize(m.received.toDouble())} / ${readableFileSize(m.size!.toDouble())}）',
      UpdateStep.verifying => '正在验证完整性、签名和应用身份…',
      UpdateStep.opened => '已验证并打开安装包。请先退出 olbel Desk，再把新版本拖到「应用程序」文件夹。',
      UpdateStep.error => '没有成功：${m.error}',
    };
    final canDownload = known &&
        isMacOS &&
        m.size != null &&
        (m.step == UpdateStep.available ||
            m.step == UpdateStep.opened ||
            m.step == UpdateStep.error);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('当前版本：${m.current}'),
        if (known) ...[
          const SizedBox(height: 4),
          Text('最新版本：${m.version}　发布时间：${m.publishedAt}'),
          if (m.notes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 120),
                child: SingleChildScrollView(
                    child: SelectableText(m.notes, style: muted)),
              ),
            ),
        ],
        const SizedBox(height: 4),
        Text(status,
            style: m.step == UpdateStep.error
                ? muted.copyWith(color: Theme.of(context).colorScheme.error)
                : muted),
        if (m.step == UpdateStep.downloading && m.size != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: LinearProgressIndicator(
                value: (m.received / m.size!).clamp(0, 1).toDouble()),
          ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (m.step == UpdateStep.downloading)
            OutlinedButton(onPressed: m.cancel, child: const Text('取消下载'))
          else if (m.configured)
            OutlinedButton(
                onPressed: m.busy ? null : m.check, child: const Text('检查更新')),
          if (canDownload)
            FilledButton(onPressed: m.download, child: const Text('下载并验证')),
          if (m.remind)
            TextButton(onPressed: m.later, child: const Text('稍后提醒')),
          if (!m.configured || (known && !isMacOS))
            OutlinedButton(
                onPressed: () => launchUrlString(kBrandWebsite),
                child: const Text('打开官网')),
        ]),
      ],
    );
  }
}
