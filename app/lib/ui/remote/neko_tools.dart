import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/neko/neko_lending.dart';
import '../../state/connection_state.dart';
import '../../state/sessions_state.dart';
import '../common/app_dialog.dart';

final _localTools = Provider.autoDispose<NekoToolApi?>((ref) {
  final host = ref.watch(localConnectionProvider).value;
  final api = NekoToolApi.local(host);
  if (api != null) ref.onDispose(api.close);
  return api;
});

final _catalog = FutureProvider.autoDispose<NekoData?>((ref) async {
  final api = ref.watch(_localTools);
  if (api == null) return null;
  return api.post({'action': 'list'}).timeout(const Duration(seconds: 5));
}, retry: (_, _) => null);

/// The selection lives in the local device profile, separate from the
/// remote system settings. Host-side approval is still mandatory.
class NekoLendEditor extends ConsumerStatefulWidget {
  const NekoLendEditor({super.key, required this.selection});
  final Set<String> selection;

  @override
  ConsumerState<NekoLendEditor> createState() => _NekoLendEditorState();
}

class _NekoLendEditorState extends ConsumerState<NekoLendEditor> {
  bool expanded = false;
  @override
  Widget build(BuildContext context) {
    final chosen = widget.selection;
    final catalog = expanded ? ref.watch(_catalog) : null;
    final tools = <String, String>{
      if (Platform.isAndroid)
        for (final t in nekoDeviceTools) t['id'] as String: toolLabel(t['id'] as String),
      for (final t in (catalog?.value?['tools'] as List? ?? const [])) t['id'] as String: t['name'] as String,
    };
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('借给这台主机的工具'),
      subtitle: Text(chosen.isEmpty ? '默认关闭，仅在连接时可用' : '已选 ${chosen.length} 项，断开后停止借用'),
      onExpansionChanged: (v) => setState(() => expanded = v),
      children: [
        const Text('需被控端同意。默认供当前对话使用，其他对话调用、操作手机或使用 MCP 时在本机逐次确认。'),
        for (final id in {...tools.keys, ...chosen})
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tools[id] ?? '$id（当前离线）'),
            value: chosen.contains(id),
            onChanged: (v) => setState(() {
              if (v == true) {
                chosen.add(id);
              } else {
                chosen.remove(id);
              }
            }),
          ),
        if (catalog?.isLoading == true)
          const LinearProgressIndicator()
        else if (catalog?.value == null)
          const Text('本机引擎或 MCP 插件未就绪。'),
        TextButton(onPressed: () => ref.invalidate(_catalog), child: const Text('刷新本机 MCP 工具')),
      ],
    );
  }
}

/// Available only from the local owner UI, never through a tunnel to another Host.
class NekoManagedTools extends ConsumerStatefulWidget {
  const NekoManagedTools({super.key});
  @override
  ConsumerState<NekoManagedTools> createState() => _NekoManagedToolsState();
}

class _NekoManagedToolsState extends ConsumerState<NekoManagedTools> {
  bool busy = false;
  String? problem;
  Future<void> _manage(NekoData item, String op) async {
    if (busy) return;
    final api = ref.read(_localTools);
    if (api == null) return;
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      String? name;
      NekoData? scope;
      if (op == 'scope') {
        if (ref.read(activeConnectionProvider).value?.isLocal != true) return;
        final sessions = ref.read(sessionsProvider).value;
        scope = await showAppDialog<NekoData>(
          context: context,
          builder: (_) => NekoSessionScopeDialog(
            item: item,
            titles: {
              if (sessions != null)
                for (final s in sessions) s.sessionId: s.title ?? '',
            },
          ),
        );
        if (scope == null || !mounted || ref.read(activeConnectionProvider).value?.isLocal != true) return;
      }
      if (op == 'edit') {
        var draft = item['name'] as String;
        name = await showAppDialog<String>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('在此设备上重命名'),
            content: TextFormField(initialValue: draft, maxLength: 100, onChanged: (s) => draft = s),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialog, draft.trim()), child: const Text('保存')),
            ],
          ),
        );
        if (name == null || name.isEmpty) return;
      }
      if (!mounted || api != ref.read(_localTools)) return;
      await api
          .post({'action': 'managed', 'id': item['id'], 'op': scope == null ? op : 'edit', 'name': ?name, ...?scope})
          .timeout(const Duration(seconds: 5));
      if (mounted) ref.invalidate(_catalog);
    } on Object {
      if (mounted) problem = '操作未确认，请刷新本机工具列表';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    final catalog = ref.watch(_catalog);
    final items = (catalog.value?['managed'] as List? ?? const []).cast<NekoData>();
    if (catalog.value == null) return const SizedBox.shrink();
    return ExpansionTile(
      title: Text('由其他设备托管的工具 · ${items.length}'),
      subtitle: Text('待批准 ${items.where((t) => t['approved'] != true).length} 项 · 断开后离线'),
      children: [
        if (problem != null) Text(problem!),
        for (final item in items)
          ListTile(
            title: Text(toolLabel(item['name'] as String)),
            subtitle: Text(
              '${item['source']} · ${item['online'] == true ? '在线' : '离线'} · ${item['approved'] != true
                  ? '待批准'
                  : item['enabled'] == true
                  ? '已启用'
                  : '已停用'}',
            ),
            trailing: PopupMenuButton<String>(
              enabled: !busy,
              onSelected: (value) => _manage(item, value),
              itemBuilder: (_) => [
                if (item['approved'] != true)
                  const PopupMenuItem(value: 'approve', child: Text('批准并启用'))
                else if (item['enabled'] == true)
                  const PopupMenuItem(value: 'disable', child: Text('停用'))
                else
                  const PopupMenuItem(value: 'enable', child: Text('启用')),
                const PopupMenuItem(value: 'scope', child: Text('会话范围')),
                const PopupMenuItem(value: 'edit', child: Text('重命名')),
                const PopupMenuItem(value: 'remove', child: Text('移除托管')),
              ],
            ),
          ),
        TextButton(onPressed: busy ? null : () => ref.invalidate(_catalog), child: const Text('刷新托管列表')),
      ],
    );
  }
}

/// The device's default selection is live. Persist only local overrides,
/// including rules for sessions no longer in the visible project list.
class NekoSessionScopeDialog extends StatefulWidget {
  const NekoSessionScopeDialog({super.key, required this.item, required this.titles});
  final NekoData item;
  final Map<String, String> titles;

  @override
  State<NekoSessionScopeDialog> createState() => _NekoSessionScopeDialogState();
}

class _NekoSessionScopeDialogState extends State<NekoSessionScopeDialog> {
  Set<String> _ids(String key) => (widget.item[key] as List? ?? const []).cast<String>().toSet();
  late final extra = _ids('extra'), blocked = _ids('blocked'), active = _ids('sessions');
  late final all = {...active, ...extra, ...blocked, ...widget.titles.keys};
  String query = '';

  @override
  Widget build(BuildContext context) {
    final matches = all.where((id) => '$id ${widget.titles[id] ?? ''}'.toLowerCase().contains(query)).toList();
    final tooMany = extra.length > 128 || blocked.length > 128;
    return AlertDialog(
      title: const Text('会话范围'),
      content: SizedBox(
        width: double.maxFinite,
        height: MediaQuery.sizeOf(context).height * .46,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tooMany ? '额外允许和禁止各最多 128 项' : '按连接时，仅向主控打开的会话提供。设备离线后工具停用。'),
            TextField(
              decoration: const InputDecoration(hintText: '搜索标题或会话 ID'),
              onChanged: (value) => setState(() => query = value.toLowerCase().trim()),
            ),
            if (matches.isEmpty) const Text('没有匹配的会话'),
            Expanded(
              child: ListView.builder(
                itemCount: matches.length,
                itemBuilder: (context, i) {
                  final id = matches[i];
                  final title = widget.titles[id] ?? '';
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(title.isEmpty ? '未命名会话' : title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(id, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: DropdownButton<String>(
                      value: blocked.contains(id)
                          ? 'deny'
                          : extra.contains(id)
                          ? 'allow'
                          : 'auto',
                      items: const [
                        DropdownMenuItem(value: 'auto', child: Text('按连接')),
                        DropdownMenuItem(value: 'allow', child: Text('额外允许')),
                        DropdownMenuItem(value: 'deny', child: Text('禁止')),
                      ],
                      onChanged: (rule) => setState(() {
                        blocked.remove(id);
                        extra.remove(id);
                        if (rule == 'deny') blocked.add(id);
                        if (rule == 'allow') extra.add(id);
                      }),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: tooMany
              ? null
              : () => Navigator.pop(context, {'extra': extra.toList(), 'blocked': blocked.toList()}),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
