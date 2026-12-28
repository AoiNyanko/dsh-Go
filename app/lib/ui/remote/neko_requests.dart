import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/neko/neko_ffi.dart';
import '../../remote/neko/neko_host_link.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/app_dialog.dart';
import '../engine_settings/engine_settings_hub.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';

class NekoHostActions extends ConsumerWidget {
  const NekoHostActions(this.host, {super.key, this.fromSwitcher = false});

  final HostRef host;
  final bool fromSwitcher;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (host.kind != HostKind.neko ||
        ref.watch(activeHostProvider) != host ||
        ref.watch(hostLinkStatusProvider(host)).value?.isConnected != true) {
      return const SizedBox.shrink();
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsTile(
          icon: AppIcons.configure,
          title: '远端 Harness 设置',
          subtitle: '修改 ${host.name ?? host.id} 的引擎与插件参数',
          onTap: () {
            final client = ref.read(hostLinkProvider(host))?.currentClient;
            if (client == null ||
                ref.read(activeHostProvider) != host ||
                !identical(client, ref.read(activeConnectionProvider).value?.client)) {
              return;
            }
            final navigator = Navigator.of(context);
            if (fromSwitcher) navigator.pop();
            unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const EngineSettingsHubPage())));
          },
        ),
        NekoRequestsTile(host),
      ],
    );
  }
}

class NekoRequestsTile extends ConsumerWidget {
  const NekoRequestsTile(this.host, {super.key});
  final HostRef host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(hostLinkStatusProvider(host)).value?.isConnected != true) return const SizedBox.shrink();
    return SettingsTile(
      icon: AppIcons.verified,
      title: '接入申请',
      subtitle: '仅本次连接获机主授权后可代批',
      onTap: () {
        final link = ref.read(hostLinkProvider(host));
        if (link is! NekoHostLink) return;
        final client = link.currentClient;
        final name = link.config.name;
        showAppDialog<void>(
          context: context,
          builder: (_) => NekoRequestsDialog(
            name: name,
            send: (cmd, {id}) {
              if (client == null || !identical(client, link.currentClient)) {
                throw const NekoFfiException('连接已变更，请重新打开审批列表');
              }
              return link.requests(cmd, id: id);
            },
          ),
        );
      },
    );
  }
}

class NekoRequestsDialog extends StatefulWidget {
  const NekoRequestsDialog({super.key, required this.name, required this.send});

  final String name;
  final Future<Map<String, dynamic>> Function(String cmd, {int? id}) send;

  @override
  State<NekoRequestsDialog> createState() => _NekoRequestsDialogState();
}

class _NekoRequestsDialogState extends State<NekoRequestsDialog> {
  List<Map<String, dynamic>> _pending = const [];
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_run('list'));
  }

  Future<void> _run(String cmd, {int? id}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final response = await widget.send(cmd, id: id);
      if (!mounted) return;
      if (response['ok'] != true) {
        _pending = const [];
        _message = switch (response['error']) {
          'request not found' || 'request expired' => '申请已处理或已过期，请刷新列表',
          'not delegated' || 'owner only' => '当前连接没有代批权限，请机主单独授权',
          _ => '代批不可用，请确认机主已授权并更新两端程序',
        };
      } else if (cmd == 'list') {
        _pending = (response['pending'] as List).cast<Map<String, dynamic>>();
      } else {
        _pending = _pending.where((item) => item['id'] != id).toList();
        _message = cmd == 'approve' ? '已同意接入' : '已拒绝接入';
      }
    } on NekoFfiException catch (e) {
      _pending = const [];
      _message = e.message;
    } on Object {
      _pending = const [];
      _message = '无法确认结果，请刷新列表';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('接入申请 · ${widget.name}'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_message case final message?) Text(message),
          if (!_busy && _message == null && _pending.isEmpty) const Text('暂无待处理申请'),
          for (final request in _pending) ...[
            const SizedBox(height: 12),
            Text('设备 ${request['client_id']} · 已等待 ${request['age_secs']} 秒'),
            Text('请求服务  ${(request['services'] as List).join('、')}'),
            SelectableText('公钥  ${request['key']}', style: Theme.of(context).textTheme.bodySmall),
            Wrap(
              spacing: 12,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _run('deny', id: request['id'] as int),
                  child: const Text('拒绝'),
                ),
                FilledButton(
                  onPressed: _busy ? null : () => _run('approve', id: request['id'] as int),
                  child: const Text('同意接入'),
                ),
              ],
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: _busy ? null : () => _run('list'), child: const Text('刷新')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
    ],
  );
}
