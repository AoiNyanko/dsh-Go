import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/neko/neko_ffi.dart';
import '../../remote/neko/neko_host_config.dart';
import '../../remote/neko/neko_invite.dart';
import '../../remote/neko/neko_server.dart';
import '../../remote/neko/neko_server_fields.dart';
import '../../remote/neko/neko_share_profile.dart';
import '../../runtime/runtime_state.dart';
import '../common/app_dialog.dart';
import '../settings/settings_widgets.dart';
import '../share/qr_code.dart';
import '../theme/app_icons.dart';
import 'neko_tools.dart';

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

  Future<void> start(NekoServer server) async {
    if (_handle != null || state['busy'] == true || state['stopping'] == true) return;
    final epoch = ++_epoch;
    bool current() => ref.mounted && epoch == _epoch;
    var stage = '检查本机插件';
    void progress(String label) {
      stage = label;
      state = {'busy': true, 'stage': label};
    }

    progress(stage);
    try {
      final files = await NekoShareProfile.current();
      if (await FileSystemEntity.type(files.socket) != FileSystemEntityType.unixDomainSock) {
        if (current()) await stop('未找到共享插件，请在普通模式下启动本机引擎');
        return;
      }
      if (!current()) return;
      progress('准备本机身份和服务器配置');
      final profile = await files.prepare(server);
      if (!current()) return;
      progress('启动本机共享服务');
      final h = (await NekoFfi.host({'action': 'start', ...files.args}))['handle'] as int;
      if (!current()) {
        await _close(h);
        return;
      }
      _handle = h;
      progress('向 hbbs 注册设备');
      for (var i = 0; i < 90 && current(); i++) {
        final ready = await NekoFfi.host({'action': 'ready', 'handle': h});
        if (!current()) return;
        if (ready['registered'] == true) {
          state = {'live': true, 'id': profile.peer, 'server': profile.server.host, 'profile': profile};
          _timer = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(refresh()));
          await refresh();
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (current()) await stop('本机已启动，但 hbbs 注册超时。请核对信令地址、网络和服务器状态');
    } on Object catch (e) {
      if (current()) await stop(shareProblem(stage, e));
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
      if (ref.mounted && h == _handle) {
        state = {...reply, 'live': true, 'server': state['server'], 'profile': state['profile']};
      }
    } on Object catch (e) {
      if (ref.mounted && h == _handle) await stop(shareProblem('读取本机共享状态', e));
    } finally {
      _reading = false;
    }
  }

  Future<void> decide(String cmd, {int? id, String? session, String? device, bool? enable}) async {
    final h = _handle;
    if (h == null) return;
    try {
      await NekoFfi.host({
        'action': 'admin',
        'handle': h,
        'request': {'cmd': cmd, 'id': ?id, 'session': ?session, 'device': ?device, 'enable': ?enable},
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
  final _editor = NekoServerEditor();
  final _paste = TextEditingController();
  bool _loading = true;
  String _mode = 'manual';
  String? _problem;
  bool _showPassword = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final profile = await NekoShareProfile.current();
      final server = await profile.load();
      if (mounted && server != null) _editor.fill(server);
    } on Object catch (e) {
      if (mounted) _problem = shareProblem('读取现有共享配置', e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _editor.dispose();
    _paste.dispose();
    super.dispose();
  }

  void _fill(NekoServer server) {
    setState(() {
      _editor.fill(server);
      _mode = 'manual';
      _problem = null;
      _paste.clear();
    });
  }

  void _parse() {
    try {
      final text = _paste.text;
      _fill(NekoInvite.matches(text) ? NekoInvite.decode(text).server : NekoServer.decode(text));
    } on FormatException {
      setState(() => _problem = '请粘贴完整的服务器配置或配对链接');
    }
  }

  void _start() {
    try {
      final server = _editor.read();
      setState(() {
        _problem = null;
        _showPassword = false;
      });
      unawaited(ref.read(_sharing.notifier).start(server));
    } on FormatException catch (e) {
      setState(() => _problem = e.message);
    }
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
            if (!live && !busy && !_loading) ...[
              Wrap(
                spacing: 6,
                children: [
                  for (final choice in [('manual', '手动填写'), ('paste', '粘贴配置'), if (hosts.isNotEmpty) ('used', '已有服务器')])
                    ChoiceChip(
                      selected: _mode == choice.$1,
                      label: Text(choice.$2),
                      showCheckmark: false,
                      onSelected: (_) => setState(() {
                        _mode = choice.$1;
                        _problem = null;
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (_mode == 'manual') NekoServerFields(editor: _editor),
              if (_mode == 'paste')
                TextField(
                  controller: _paste,
                  maxLines: 3,
                  enableSuggestions: false,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'RustDesk 服务器配置', hintText: '粘贴配置或配对链接'),
                ),
              if (_mode == 'used')
                for (final h in hosts)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(h.name),
                    subtitle: Text(h.server),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      try {
                        _fill(h.serverConfig);
                      } on FormatException {
                        setState(() => _problem = '已保存的服务器配置有误，请先编辑该主机');
                      }
                    },
                  ),
            ],
            if (busy || _loading) const LinearProgressIndicator(),
            if (busy) Text('${s['stage']}…'),
            if ((_problem ?? s['error']) case final String error)
              Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (live) ...[
              const NekoManagedTools(),
              SelectableText('共享 ID  ${s['id']}\n${s['server']}'),
              if (s['profile'] case final NekoInvite profile)
                TextButton.icon(
                  icon: const Icon(Icons.qr_code),
                  label: const Text('显示配对码和邀请链接'),
                  onPressed: () => showNekoInvitation(context, profile),
                ),
              if (s['temp_password'] case final String pass)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SelectableText('临时密码  ${_showPassword ? pass : '••••••••'}'),
                    IconButton(
                      onPressed: () => setState(() => _showPassword = !_showPassword),
                      icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                      tooltip: _showPassword ? '隐藏' : '显示',
                    ),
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
              for (final device in (s['devices'] as List? ?? const []))
                SwitchListTile(
                  title: Text('设备 ${device['client_id']} · 重连后继续代批'),
                  subtitle: SelectableText('仅在相同公钥和权限重新验证后生效\n${device['key']}'),
                  value: device['delegated'] == true,
                  onChanged: (enabled) =>
                      model.decide('device_delegation', device: device['id'] as String, enable: enabled),
                ),
              for (final p in (s['sessions'] as List? ?? const [])) ...[
                SelectableText('已连接 · ${p['client_id']}\n${p['key']}'),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () =>
                          model.decide(p['delegated'] == true ? 'revoke' : 'delegate', session: p['session'] as String),
                      child: Text(p['delegated'] == true ? '撤销代批' : '本次代批'),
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
        else if (_mode == 'paste')
          FilledButton(onPressed: _parse, child: const Text('解析并核对'))
        else if (_mode == 'manual')
          FilledButton(
            onPressed: running && !_loading && s['stopping'] != true ? _start : null,
            child: Text(s['error'] != null ? '重新共享' : '开始共享'),
          ),
      ],
    );
  }
}

Future<void> showNekoInvitation(BuildContext context, NekoInvite profile) {
  final link = profile.encode();
  final tooLong = link.length > NekoInvite.maxLength;
  return showAppDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('配对本机 Harness'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (tooLong)
              const Text('配对链接超出长度限制，请减少中继规则后重试。')
            else if (link.length <= 2048 && QrCode.versionFor(utf8.encode(link).length, QrEcc.medium) != null)
              FittedBox(child: QrCodeView(data: link, size: 288, quietZone: 4))
            else
              const Text('配置较长，请复制配对链接'),
            const SizedBox(height: 12),
            SelectableText('设备 ID  ${profile.peer}'),
            const Text('包含地址、设备 ID、公钥及网络规则。扫码后仍需通过身份验证。'),
            ExpansionTile(title: const Text('本机设备公钥'), children: [SelectableText(profile.hostKey)]),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('关闭')),
        if (!tooLong)
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              if (dialog.mounted) Navigator.pop(dialog);
            },
            child: const Text('复制邀请链接'),
          ),
      ],
    ),
  );
}
