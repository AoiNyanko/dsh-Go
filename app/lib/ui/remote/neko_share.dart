import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../remote/neko/neko_ffi.dart';
import '../../remote/neko/neko_host_config.dart';
import '../../remote/neko/neko_server.dart';
import '../../runtime/runtime_state.dart';
import '../common/app_dialog.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';

typedef _Reply = Map<String, dynamic>;

// Lives with the runtime, not the route or the selected remote workspace.
final _sharing = NotifierProvider<_Sharing, _Reply>(_Sharing.new);

class _Sharing extends Notifier<_Reply> {
  int? _handle;
  int _epoch = 0;
  bool _reading = false;
  Timer? _timer;

  @override
  _Reply build() {
    ref.listen(localRuntimeProvider.select((v) => (v.status.isRunning, v.status.baseUrl, v.status.token)), (old, next) {
      if (old != next) unawaited(stop());
    });
    ref.onDispose(() {
      _epoch++;
      _timer?.cancel();
      final h = _handle;
      if (h != null) unawaited(_close(h));
    });
    return const {};
  }

  Future<void> _close(int handle) async {
    await NekoFfi.host({'action': 'stop', 'handle': handle});
  }

  Future<void> stop([String? message]) async {
    final epoch = ++_epoch;
    _timer?.cancel();
    final h = _handle;
    _handle = null;
    state = {'stopping': true};
    try {
      if (h != null) await _close(h);
    } finally {
      if (ref.mounted && epoch == _epoch) state = {'error': ?message};
    }
  }

  Future<void> start(String server) async {
    if (_handle != null || state['busy'] == true || state['stopping'] == true) return;
    final epoch = ++_epoch;
    bool current() => ref.mounted && epoch == _epoch;
    state = {'busy': true};
    try {
      final files = (await getApplicationSupportDirectory()).path;
      final socket = '$files/runtime/rootfs/opt/dsh-app/nt/share.sock';
      if (await FileSystemEntity.type(socket) != FileSystemEntityType.unixDomainSock) {
        throw const FormatException('请先启动本机引擎并确认已加载 NekoTunnel 插件');
      }
      final config = '$files/nekotunnel-host.json';
      final fresh = !await File(config).exists();
      if (fresh && server.trim().isEmpty) throw const FormatException('首次共享请粘贴 RustDesk 服务器配置');
      final args = {'config': config, 'endpoint': socket};
      if (!current()) return;
      final profile = await NekoFfi.host({
        'action': 'prepare',
        ...args,
        if (fresh) 'server_config': NekoServer.decode(server.trim()).encode(),
      });
      if (!current()) return;
      final h = (await NekoFfi.host({'action': 'start', ...args}))['handle'] as int;
      if (!current()) {
        await _close(h);
        return;
      }
      _handle = h;
      for (var i = 0; i < 90 && current(); i++) {
        final ready = await NekoFfi.host({'action': 'ready', 'handle': h});
        if (!current()) return;
        if (ready['registered'] == true) {
          state = {'live': true, 'id': profile['id'], 'server': profile['server']};
          _timer = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(refresh()));
          await refresh();
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (current()) await stop('设备注册超时，请核对网络和服务器');
    } on FormatException catch (e) {
      if (current()) await stop(e.message);
    } on Object {
      if (current()) await stop('无法启动共享，请检查插件、引擎和服务器配置');
    }
  }

  Future<void> refresh() async {
    final h = _handle;
    if (h == null || _reading) return;
    _reading = true;
    try {
      final reply = await NekoFfi.host({
        'action': 'admin',
        'handle': h,
        'request': {'cmd': 'status'},
      });
      if (ref.mounted && h == _handle) state = {...reply, 'live': true, 'server': state['server']};
    } on Object {
      if (ref.mounted && h == _handle) await stop('共享连接已中断，请重新开启');
    } finally {
      _reading = false;
    }
  }

  Future<void> decide(String cmd, {int? id, String? session}) async {
    final h = _handle;
    if (h == null) return;
    try {
      await NekoFfi.host({
        'action': 'admin',
        'handle': h,
        'request': {'cmd': cmd, 'id': ?id, 'session': ?session},
      });
      if (ref.mounted && h == _handle) await refresh();
    } on Object {
      if (ref.mounted && h == _handle) state = {...state, 'error': '操作未确认，请核对最新列表'};
    }
  }
}

class NekoShareTile extends ConsumerWidget {
  const NekoShareTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    final s = ref.watch(_sharing);
    return SettingsTile(
      icon: AppIcons.permissions,
      title: '共享本机 Harness',
      subtitle: s['live'] == true
          ? '共享中 · ${s['id']} · ${(s['pending'] as List?)?.length ?? 0} 个申请'
          : '允许其他设备通过 ID 连接本机引擎',
      onTap: () => showAppDialog<void>(context: context, builder: (_) => const _ShareDialog()),
    );
  }
}

class _ShareDialog extends ConsumerStatefulWidget {
  const _ShareDialog();
  @override
  ConsumerState<_ShareDialog> createState() => _ShareState();
}

class _ShareState extends ConsumerState<_ShareDialog> {
  final server = TextEditingController();
  bool known = false;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final files = (await getApplicationSupportDirectory()).path;
    if (await File('$files/nekotunnel-host.json').exists() && mounted) setState(() => known = true);
  }

  @override
  void dispose() {
    server.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(_sharing);
    final model = ref.read(_sharing.notifier);
    final running = ref.watch(localRuntimeProvider.select((x) => x.status.isRunning));
    final hosts = ref.watch(nekoHostsProvider).hosts;
    final live = s['live'] == true;
    final busy = s['busy'] == true;
    return AlertDialog(
      title: const Text('共享本机 Harness'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('获准设备可操作整个本机 Harness，包括执行命令、修改文件与设置。关闭面板仍继续共享，停止引擎会结束共享。'),
            const SizedBox(height: 12),
            if (!running) const Text('请先启动本机引擎。'),
            if (!live && !busy && !known) ...[
              TextField(
                controller: server,
                decoration: const InputDecoration(labelText: 'RustDesk 服务器配置', hintText: '粘贴服务器导出串'),
              ),
              for (final h in hosts)
                TextButton(
                  onPressed: () {
                    server.text = NekoServer(host: h.server, relay: h.relay, key: h.serverKey, api: h.api).encode();
                  },
                  child: Text('使用 ${h.name} 的服务器'),
                ),
            ],
            if (busy) const LinearProgressIndicator(),
            if (s['error'] case final String error) Text(error),
            if (live) ...[
              SelectableText('共享 ID  ${s['id']}\n${s['server']}'),
              if (s['temp_password'] case final String pass)
                Wrap(
                  children: [
                    SelectableText('临时密码  $pass'),
                    TextButton(onPressed: () => model.decide('refresh_password'), child: const Text('换一换')),
                  ],
                ),
              for (final p in (s['pending'] as List? ?? const [])) ...[
                SelectableText('接入申请 · ${p['client_id']}\n${p['key']}'),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () => model.decide('deny', id: p['id'] as int),
                      child: const Text('拒绝'),
                    ),
                    FilledButton(
                      onPressed: () => model.decide('approve', id: p['id'] as int),
                      child: const Text('同意接入'),
                    ),
                  ],
                ),
              ],
              for (final p in (s['sessions'] as List? ?? const [])) ...[
                SelectableText('已连接 · ${p['client_id']}\n${p['key']}'),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () =>
                          model.decide(p['delegated'] == true ? 'revoke' : 'delegate', session: p['session'] as String),
                      child: Text(p['delegated'] == true ? '撤销代批' : '授权代批'),
                    ),
                    TextButton(
                      onPressed: () => model.decide('disconnect', session: p['session'] as String),
                      child: const Text('断开'),
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭面板')),
        if (live || busy)
          FilledButton(onPressed: () => model.stop(), child: Text(busy ? '取消' : '停止共享'))
        else
          FilledButton(
            onPressed: running && s['stopping'] != true ? () => model.start(server.text) : null,
            child: const Text('开始共享'),
          ),
      ],
    );
  }
}
