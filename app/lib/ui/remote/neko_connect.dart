import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/link_status.dart';
import '../../remote/neko/neko_host_config.dart';
import '../../remote/neko/neko_host_link.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../common/app_dialog.dart';

/// Keep the candidate link alive until the active connection takes ownership.
/// The current chat must remain usable after a rejected or cancelled login.
Future<bool> activateNekoHost(BuildContext context, WidgetRef ref, HostRef host) async {
  final previous = ref.read(activeHostProvider);
  final config = ref.read(nekoHostsProvider).byId(host.id);
  if (config == null) return false;
  if (config.requireOtp) {
    String value = '';
    final code = await showAppDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('动态验证码 · ${config.peerId}'),
        content: TextField(
          autofocus: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (text) => value = text,
          onSubmitted: (text) {
            if (text.length == 6) Navigator.pop(dialog, text);
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              if (value.length == 6) Navigator.pop(dialog, value);
            },
            child: const Text('连接'),
          ),
        ],
      ),
    );
    if (!context.mounted || code == null || ref.read(activeHostProvider) != previous) return false;
    if (config.connectionKey != ref.read(nekoHostsProvider).byId(host.id)?.connectionKey) return false;
    ref.read(nekoHostsProvider.notifier).supplyOtp(config, code);
  }
  final container = ProviderScope.containerOf(context, listen: false);
  final lease = container.listen(hostLinkProvider(host), (_, _) {});
  try {
    final link = lease.read();
    if (link == null) return false;
    final ready = await showAppDialog<(DshClient, Set<String>)>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ConnectDialog(link: link, config: config),
    );
    if (ready == null && link is NekoHostLink) link.cancelPending();
    if (ready == null || !context.mounted || ref.read(activeHostProvider) != previous) return false;
    if (!identical(lease.read(), link) || !identical(link.currentClient, ready.$1)) return false;
    ref.read(activeHostProvider.notifier).selectConnected(host, ready.$2);
    return true;
  } finally {
    lease.close();
  }
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.link, required this.config});
  final HostLink link;
  final NekoHostConfig config;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  String? _failure;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    try {
      final client = await widget.link.open().timeout(
        const Duration(seconds: 125),
        onTimeout: () {
          final link = widget.link;
          if (mounted && link is NekoHostLink) link.cancelPending();
          throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '建立隧道超时，请检查协议和中继配置后重试');
        },
      );
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != true) {
        setState(() => _failure = '连接窗口已失去焦点，请重新选择主机');
        return;
      }
      setState(() => _reading = true);
      final sessions = await client.listSessions().timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != true) {
        setState(() => _failure = '连接窗口已失去焦点，请重新选择主机');
        return;
      }
      Navigator.pop(context, (client, sessions.map((s) => s.sessionId).toSet()));
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _failure = error is HostLinkError
            ? error.message
            : _reading
            ? '无法读取远程会话列表'
            : '无法连接远程主机';
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.config.name),
    content: StreamBuilder<HostLinkStatus>(
      stream: widget.link.statuses,
      initialData: widget.link.status,
      builder: (context, status) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('NekoTunnel · ${widget.config.peerId}'),
          const SizedBox(height: 12),
          Text(_failure ?? (_reading ? '正在读取会话列表…' : status.data?.detail ?? '正在连接…')),
          if (_failure == null) ...[const SizedBox(height: 16), const LinearProgressIndicator()],
        ],
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(_failure == null ? '取消' : '关闭'))],
  );
}
