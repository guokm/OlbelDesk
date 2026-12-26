import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../models/device_book.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';
import '../../common.dart';

const kSuggestedGroups = ['我的电脑', '公司电脑', '家庭电脑', '常用设备'];

/// Asks for a group name. Null when cancelled, empty for no group.
Future<String?> askGroupName(BuildContext context,
        {required String title, String initial = '', bool allowEmpty = true}) =>
    showDialog<String>(
        context: context,
        builder: (_) => _GroupNameDialog(title, initial, allowEmpty));

class _GroupNameDialog extends StatefulWidget {
  final String title;
  final String initial;
  final bool allowEmpty;
  const _GroupNameDialog(this.title, this.initial, this.allowEmpty);

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = controller.text.trim();
    void submit() {
      if (name.isNotEmpty || widget.allowEmpty) Navigator.pop(context, name);
    }

    return AlertDialog(
      title: Text(widget.title, style: const TextStyle(fontSize: 17)),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: DeviceBook.maxGroupLength,
              decoration: InputDecoration(
                  hintText: widget.allowEmpty ? '分组名，留空表示不分组' : '分组名'),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => submit(),
            ),
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final n in {
                ...DeviceBook.instance.names,
                ...kSuggestedGroups
              })
                ActionChip(
                    label: Text(n, style: const TextStyle(fontSize: 12)),
                    onPressed: () => setState(() => controller.text = n)),
            ]),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
            onPressed: name.isEmpty && !widget.allowEmpty ? null : submit,
            child: const Text('确定')),
      ],
    );
  }
}

/// Edits many devices at once. Nothing is stored before "save".
class DeviceOrganizer extends StatefulWidget {
  final List<Peer> peers;
  final Set<String> favorites;
  const DeviceOrganizer(
      {super.key, required this.peers, required this.favorites});

  @override
  State<DeviceOrganizer> createState() => _DeviceOrganizerState();
}

class _DeviceOrganizerState extends State<DeviceOrganizer> {
  final book = DeviceBook.instance;
  late Map<String, DeviceEntry> devices = {
    for (final p in widget.peers)
      p.id: DeviceEntry(
          name: p.alias, group: book.groupOf(p.id), pinned: book.isPinned(p.id))
  };
  late final before = Map.of(devices);
  late final hosts = {for (final p in widget.peers) p.id: p.hostname};
  late final favorites = {...widget.favorites};
  final selected = <String>{};
  String search = '';
  bool busy = false;

  Set<String> get imported => {...devices.keys}..removeAll(before.keys);

  Map<String, String> get groups =>
      {for (final e in devices.entries) e.key: e.value.group};

  void setGroups(Map<String, String> groups) => setState(() => devices = {
        for (final e in devices.entries)
          e.key: DeviceEntry(
              name: e.value.name,
              group: groups[e.key] ?? '',
              pinned: e.value.pinned)
      });

  Future<void> run(Future<void> Function() work) async {
    setState(() => busy = true);
    try {
      await work();
    } on FormatException {
      showToast('设备列表格式不正确，请选择 olbel Desk 导出的文件');
    } catch (error) {
      debugPrint('Device list: $error');
      showToast('操作失败，请检查文件权限后重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> importList() async {
    final result = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    final path = result?.files.single.path;
    if (path == null || !mounted) return;
    final file = File(path);
    if (await file.length() > 2097152) throw const FormatException();
    final entries = parseDevices(await file.readAsString());
    if (!mounted) return;
    final conflicts = importConflicts(devices, entries);
    ImportConflict? choice = ImportConflict.keepLocal;
    if (conflicts.isNotEmpty) {
      choice = await showDialog<ImportConflict>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('${conflicts.length} 台设备与本机设置不同',
              style: const TextStyle(fontSize: 17)),
          content: SizedBox(
            width: 380,
            child: Text('${conflicts.take(8).map((id) {
              final l = devices[id]!, f = entries[id]!;
              String show(DeviceEntry d) =>
                  [d.name, d.group].where((s) => s.isNotEmpty).join(' / ');
              return '$id：本机「${show(l)}」，文件「${show(f)}」';
            }).join('\n')}${conflicts.length > 8 ? '\n…' : ''}'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消导入')),
            TextButton(
                onPressed: () => Navigator.pop(context, ImportConflict.useFile),
                child: const Text('使用文件内容')),
            FilledButton(
                onPressed: () =>
                    Navigator.pop(context, ImportConflict.keepLocal),
                child: const Text('保留本机设置')),
          ],
        ),
      );
    }
    if (choice == null || !mounted) return;
    setState(() => devices = mergeDevices(devices, entries, choice!));
    showToast('已读取 ${entries.length} 台设备，保存后生效');
  }

  Future<void> exportList() async {
    final ids = selected.isEmpty ? devices.keys.toSet() : {...selected};
    final json = exportDevices({
      for (final e in devices.entries)
        if (ids.contains(e.key)) e.key: e.value
    });
    final path = await FilePicker.platform.saveFile(
        dialogTitle: '导出设备列表',
        fileName: 'olbel-devices.json',
        type: FileType.custom,
        allowedExtensions: ['json']);
    if (path == null) return;
    await File(path).writeAsString(json, flush: true);
    showToast('已导出 ${ids.length} 台设备（ID、名称、分组，不含密码和备注）');
  }

  Future<void> save() async {
    for (final MapEntry(key: id, value: d) in devices.entries) {
      if (d.name.isNotEmpty && d.name != (before[id]?.name ?? '')) {
        await bind.mainSetPeerAlias(id: id, alias: d.name);
      }
    }
    // Read again: another window may have changed the favorites meanwhile.
    final removed = widget.favorites.difference(favorites);
    final stored = await bind.mainGetFav();
    await bind.mainStoreFav(
        favs: {...stored, ...imported}.difference(removed).toList());
    await book.save(
      groups: {...book.groups, ...groups},
      pins: {
        ...book.pins.where((id) => !devices.containsKey(id)),
        for (final e in devices.entries)
          if (e.value.pinned) e.key
      },
    );
    bind.mainLoadFavPeers();
    bind.mainLoadRecentPeers();
    if (mounted) Navigator.pop(context);
  }

  Future<void> manageGroups() => showDialog<void>(
        context: context,
        builder: (context) => StatefulBuilder(builder: (context, refresh) {
          final names = groups.values.where((n) => n.isNotEmpty).toSet().toList()
            ..sort();
          return AlertDialog(
            title: const Text('分组', style: TextStyle(fontSize: 17)),
            content: SizedBox(
              width: 360,
              height: 280,
              child: names.isEmpty
                  ? const Center(child: Text('还没有分组，先选中设备再点「移到分组」'))
                  : ListView(children: [
                      for (final name in names)
                        ListTile(
                          dense: true,
                          title: Text(name, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              '${groups.values.where((n) => n == name).length} 台设备'),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                tooltip: '重命名',
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                onPressed: () async {
                                  final to = await askGroupName(context,
                                      title: '重命名「$name」',
                                      initial: name,
                                      allowEmpty: false);
                                  if (to == null || !mounted) return;
                                  setGroups(renameGroup(groups, name, to));
                                  refresh(() {});
                                }),
                            IconButton(
                                tooltip: '删除分组，设备保留',
                                icon: const Icon(Icons.delete_outline, size: 18),
                                onPressed: () {
                                  setGroups(deleteGroup(groups, name));
                                  refresh(() {});
                                }),
                          ]),
                        )
                    ]),
            ),
            actions: [
              FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('完成'))
            ],
          );
        }),
      );

  bool matches(String id) {
    final d = devices[id]!, s = search.trim().toLowerCase();
    return s.isEmpty ||
        [id, d.name, d.group, hosts[id] ?? '']
            .any((v) => v.toLowerCase().contains(s));
  }

  @override
  Widget build(BuildContext context) {
    final ids = devices.keys.where(matches).toList();
    final allSelected = ids.isNotEmpty && ids.every(selected.contains);
    final none = busy || selected.isEmpty;
    final allPinned =
        selected.isNotEmpty && selected.every((id) => devices[id]!.pinned);
    return AlertDialog(
      title: Text('管理设备 · 已选 ${selected.length}',
          style: const TextStyle(fontSize: 17)),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(children: [
          Row(children: [
            Expanded(
              child: TextField(
                decoration: const InputDecoration(
                    isDense: true,
                    hintText: '搜索 ID、名称、主机名或分组',
                    prefixIcon: Icon(Icons.search_rounded, size: 18)),
                onChanged: (v) => setState(() => search = v),
              ),
            ),
            TextButton(
                onPressed: busy ? null : manageGroups,
                child: const Text('分组…')),
            TextButton(
                onPressed: busy ? null : () => run(importList),
                child: const Text('导入')),
            TextButton(
                onPressed:
                    busy || devices.isEmpty ? null : () => run(exportList),
                child: Text(selected.isEmpty ? '导出全部' : '导出所选')),
          ]),
          Expanded(
            child: ids.isEmpty
                ? const Center(child: Text('没有设备'))
                : ListView.builder(
                    itemCount: ids.length,
                    itemBuilder: (_, i) {
                      final id = ids[i], d = devices[id]!;
                      return CheckboxListTile(
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: selected.contains(id),
                          title: Text(d.name.isEmpty ? id : d.name,
                              overflow: TextOverflow.ellipsis),
                          subtitle: Text([
                            if (d.name.isNotEmpty) id,
                            d.group.isEmpty ? '未分组' : d.group,
                            if (d.pinned) '已置顶',
                            if (imported.contains(id))
                              '待加入收藏'
                            else if (favorites.contains(id))
                              '已收藏'
                            else if (widget.favorites.contains(id))
                              '将取消收藏',
                          ].join(' · ')),
                          onChanged: busy
                              ? null
                              : (v) => setState(() => v == true
                                  ? selected.add(id)
                                  : selected.remove(id)));
                    }),
          ),
          const Divider(height: 12),
          Row(children: [
            TextButton(
                onPressed: busy || ids.isEmpty
                    ? null
                    : () => setState(() => allSelected
                        ? selected.removeAll(ids)
                        : selected.addAll(ids)),
                child: Text(allSelected ? '取消全选' : '全选')),
            const Spacer(),
            TextButton(
                onPressed: none
                    ? null
                    : () => setState(() {
                          for (final id in selected) {
                            final d = devices[id]!;
                            devices[id] = DeviceEntry(
                                name: d.name,
                                group: d.group,
                                pinned: !allPinned);
                          }
                        }),
                child: Text(allPinned ? '取消置顶' : '置顶')),
            TextButton(
                onPressed: none || !selected.any(favorites.contains)
                    ? null
                    : () => setState(() => favorites.removeAll(selected)),
                child: const Text('取消收藏')),
            TextButton(
                onPressed: none
                    ? null
                    : () async {
                        final to = await askGroupName(context,
                            title: '移动 ${selected.length} 台设备');
                        if (to == null || !mounted) return;
                        setGroups(
                            {...groups, for (final id in selected) id: to});
                      },
                child: const Text('移到分组')),
          ]),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('取消')),
        FilledButton(
            onPressed: busy ? null : () => run(save), child: const Text('保存')),
      ],
    );
  }
}
