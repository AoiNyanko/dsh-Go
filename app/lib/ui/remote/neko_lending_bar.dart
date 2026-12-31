import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/neko/neko_ffi.dart';
import '../../remote/neko/neko_host_config.dart';
import '../../remote/neko/neko_host_link.dart';
import '../../remote/neko/neko_lending.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../common/app_dialog.dart';

class NekoLendingBar extends ConsumerWidget {
  const NekoLendingBar({super.key, required this.host, required this.session, required this.client});
  final HostRef host;
  final String session;
  final DshClient client;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(nekoHostsProvider.select((s) => s.byId(host.id)));
    if (config == null || config.lend.isEmpty) return const SizedBox.shrink();
    final link = ref.watch(hostLinkProvider(host));
    if (link is! NekoHostLink || link.currentClient != client) return const SizedBox.shrink();
    final bridge = link.bridge;
    if (bridge == null || bridge.hostKey.isEmpty || bridge.hostKey != config.hostKey) {
      return const Text('设备公钥尚未验证，已停止借用工具');
    }
    final local = config.lend.any((id) => id.startsWith('mcp__')) ? ref.watch(localConnectionProvider).value : null;
    return _LoanBar(
      key: ValueKey((bridge.handle, session, config.lend.join(','), local?.client)),
      bridge: bridge,
      config: config,
      session: session,
      local: local,
      link: link,
    );
  }
}

class _LoanBar extends ConsumerStatefulWidget {
  const _LoanBar({
    super.key,
    required this.bridge,
    required this.config,
    required this.session,
    required this.local,
    required this.link,
  });
  final NekoBridgeSession bridge;
  final NekoHostConfig config;
  final String session;
  final HostConnection? local;
  final NekoHostLink link;
  @override
  ConsumerState<_LoanBar> createState() => _LoanBarState();
}

class _LoanBarState extends ConsumerState<_LoanBar> {
  NekoLoan? _loan;
  NekoToolApi? _local;
  NekoToolApi? _remote;
  ModalRoute<Object?>? _consent;
  String _message = '正在连接本机工具…';
  bool _stopped = false;

  bool get _current =>
      mounted &&
      !_stopped &&
      widget.link.bridge == widget.bridge &&
      ref.read(activeHostProvider).kind == HostKind.neko &&
      ref.read(activeHostProvider).id == widget.config.id &&
      ref.read(currentSessionProvider) == widget.session;

  @override
  void initState() {
    super.initState();
    // Allow the previous session's bar to withdraw before starting the next poll.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current) unawaited(_start());
    });
  }

  Future<void> _start() async {
    try {
      final tools = <NekoData>[
        if (Platform.isAndroid)
          for (final t in nekoDeviceTools)
            if (widget.config.lend.contains(t['id'])) t,
      ];
      final local = _local = NekoToolApi.local(widget.local);
      if (local != null) {
        final data = await local.post({'action': 'list'}).timeout(const Duration(seconds: 5));
        tools.addAll((data['tools'] as List).cast<NekoData>().where((t) => widget.config.lend.contains(t['id'])));
      }
      await widget.link.previousLoan;
      if (!_current) return;
      if (tools.isEmpty) {
        setState(() => _message = '所选工具暂时离线');
        return;
      }
      final remote = _remote = NekoToolApi.remote(widget.bridge);
      final loan = _loan = NekoLoan(
        session: widget.session,
        tools: tools,
        send: remote.post,
        confirm: _confirm,
        onStatus: (message) {
          if (_current && _message != message) setState(() => _message = message);
        },
        execute: (tool, args) {
          if (!_current) throw StateError('source unavailable');
          return executeNekoTool(tool, args, local);
        },
      );
      setState(() => _message = '已向当前对话提供 ${tools.length} 项工具 · 同步授权状态中');
      await loan.run();
    } on Object {
      if (_current) setState(() => _message = '工具共享已停止，请检查两端插件或连接');
    } finally {
      _dismissConsent();
    }
  }

  Future<bool> _confirm(String sessionId, String tool, NekoData args) async {
    if (!_current ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final summary = tool == 'android_timer'
        ? '在本机设定 ${args['seconds']} 秒倒计时'
        : args.isEmpty
        ? ''
        : jsonEncode(args);
    final origin = sessionId == widget.session ? '当前对话' : '其他对话 · 需逐次允许';
    final decision =
        await showAppDialog<bool>(
          context: context,
          onRouteChanged: (route, _) {
            _consent = route;
            if (!_current) _dismissConsent();
          },
          builder: (dialog) => AlertDialog(
            title: const Text('允许远程对话调用本机工具？'),
            content: SingleChildScrollView(
              child: SelectableText(
                '${widget.config.name} · ${widget.config.peerId}\n$origin\n会话 ID  $sessionId\n${toolLabel(tool)}\n$summary',
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('拒绝')),
              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('允许一次')),
            ],
          ),
        ).timeout(
          const Duration(seconds: 60),
          onTimeout: () {
            _dismissConsent();
            return false;
          },
        );
    _consent = null;
    return decision == true && _current && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  void _dismissConsent() {
    final route = _consent;
    _consent = null;
    if (route == null) return;
    scheduleMicrotask(() {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _stop() {
    if (_stopped) return;
    _stopped = true;
    _dismissConsent();
    _local?.close();
    final loan = _loan, remote = _remote;
    if (loan != null) widget.link.previousLoan = loan.close().whenComplete(() => remote?.close());
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _stopped
      ? const SizedBox.shrink()
      : Row(
          children: [
            const Icon(Icons.devices, size: 17),
            const SizedBox(width: 6),
            Expanded(child: Text(_message, style: Theme.of(context).textTheme.bodySmall)),
            TextButton(onPressed: () => setState(_stop), child: const Text('停止借用')),
          ],
        );
}
