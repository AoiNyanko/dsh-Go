import 'dart:async';
import 'dart:io';

import '../../ui/share/qr_code.dart';
import '../../ui/remote/pairing_page.dart' show pairingScannerProvider;
import 'neko_server.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../ui/shell/page_frame.dart';
import 'neko_host_config.dart';

class NekoHostFormPage extends ConsumerStatefulWidget {
  const NekoHostFormPage({super.key, this.existing});
  final NekoHostConfig? existing;

  @override
  ConsumerState<NekoHostFormPage> createState() => _NekoHostFormPageState();
}

class _NekoHostFormPageState extends ConsumerState<NekoHostFormPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _peerId;
  late final TextEditingController _password;
  late final TextEditingController _server;
  late final TextEditingController _relay;
  late final TextEditingController _serverKey;
  late final TextEditingController _api;
  late String _route;
  late bool _requireOtp;
  bool _saving = false;
  bool _remember = false;
  bool _manual = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '远程 Harness');
    _peerId = TextEditingController(text: e?.peerId ?? '');
    _password = TextEditingController();
    _server = TextEditingController(text: e?.server ?? '');
    _relay = TextEditingController(text: e?.relay ?? '');
    _serverKey = TextEditingController(text: e?.serverKey ?? '');
    _api = TextEditingController(text: e?.api ?? '');
    _requireOtp = e?.requireOtp ?? false;
    _route = e?.route ?? 'auto';
  }

  @override
  void dispose() {
    _name.dispose();
    _peerId.dispose();
    _password.dispose();
    _api.dispose();
    _server.dispose();
    _relay.dispose();
    _serverKey.dispose();
    super.dispose();
  }

  void _message(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  NekoServer _readServer() => NekoServer(host: _server.text, relay: _relay.text, key: _serverKey.text, api: _api.text);

  Future<void> _import({bool scan = false}) async {
    final text = scan
        ? await Navigator.of(context).push<String>(
            MaterialPageRoute(
              builder: (context) => Scaffold(
                appBar: AppBar(title: const Text('扫描 RustDesk 服务器配置')),
                body: Center(
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: ref.read(pairingScannerProvider)(context, (value) {
                      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, value);
                    }),
                  ),
                ),
              ),
            ),
          )
        : (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted || text == null) return;
    try {
      final server = NekoServer.decode(text);
      _server.text = server.host;
      _relay.text = server.relay;
      _api.text = server.api;
      _serverKey.text = server.key;
      _message('已填入服务器配置，请核对来源和公钥后保存');
    } on FormatException {
      _message('无法识别配置，请使用包含服务器公钥的 RustDesk 配置');
    }
  }

  Future<void> _share() async {
    final String data;
    try {
      data = _readServer().encode();
    } on FormatException catch (e) {
      _message(e.message);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('RustDesk 服务器配置'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FittedBox(child: QrCodeView(data: 'config=$data', size: 260, quietZone: 4)),
              const Text('只分享服务器地址和服务器公钥，不含设备 ID、口令或本机密钥。'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: data));
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('复制配置'),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _saving) return;
    setState(() => _saving = true);
    try {
      final server = _readServer();
      final old = widget.existing;
      final peer = _peerId.text.trim().replaceAll(' ', '');
      // A different endpoint must not inherit the previous device's credentials or drafts.
      final replaced = old != null && (old.serverKey != server.key || old.peerId != peer || old.server != server.host);
      final id = old == null || replaced ? DateTime.now().microsecondsSinceEpoch.toString() : old.id;
      final cfg = NekoHostConfig(
        id: id,
        name: _name.text.trim(),
        peerId: peer,
        server: server.host,
        relay: server.relay,
        serverKey: server.key,
        api: server.api,
        service: old?.service ?? 'harness',
        requireOtp: _requireOtp,
        route: _route,
      );
      final hosts = ref.read(nekoHostsProvider.notifier);
      final password = _manual ? '' : _password.text.isEmpty ? null : _password.text;
      await hosts.save(cfg, password: password, remember: _remember);
      if (replaced) await hosts.remove(old.id);
      if (mounted) Navigator.of(context).pop(cfg);
    } on FormatException catch (e) {
      if (mounted) _message(e.message);
    } on Object {
      if (mounted) _message('保存失败，请检查本机安全存储');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
    if (existing == null) return;
    await ref.read(nekoHostsProvider.notifier).remove(existing.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final identity = ref.watch(nekoIdentityProvider).value;
    final isEdit = widget.existing != null;
    return AppPage.list(
      title: isEdit ? '编辑 NekoTunnel 主机' : '添加 NekoTunnel 主机',
      actions: [
        if (isEdit)
          IconButton(icon: const Icon(Icons.delete_outline), tooltip: '删除主机', onPressed: () => unawaited(_delete())),
      ],
      children: [
        if (identity != null)
          ExpansionTile(
            title: Text('本机 ID  ${identity.id}'),
            subtitle: const Text('仅在主机使用白名单或公钥绑定时需要'),
            children: [
              ListTile(
                title: const Text('控制端公钥'),
                subtitle: SelectableText(identity.publicKey),
                trailing: IconButton(
                  icon: const Icon(Icons.copy),
                  tooltip: '复制控制端公钥',
                  onPressed: () {
                    unawaited(Clipboard.setData(ClipboardData(text: identity.publicKey)));
                    _message('已复制本机控制端公钥');
                  },
                ),
              ),
            ],
          ),
        Wrap(
          children: [
            TextButton.icon(
              onPressed: () => _import(),
              icon: const Icon(Icons.content_paste),
              label: const Text('粘贴配置'),
            ),
            if (Platform.isAndroid || Platform.isIOS)
              TextButton.icon(
                onPressed: () => _import(scan: true),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('扫码'),
              ),
            TextButton.icon(onPressed: _share, icon: const Icon(Icons.share_outlined), label: const Text('分享服务器')),
          ],
        ),
        Form(
          key: _formKey,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: '显示名称'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? '请输入名称' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _peerId,
                  decoration: const InputDecoration(labelText: 'RustDesk 设备 ID', hintText: '远程主机 ID'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? '请输入设备 ID' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _password,
                  enabled: !_manual,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: '主机口令',
                    helperText: isEdit && !_manual ? '留空保留原口令，变更设备时须重新授权' : '留空则请求机主手动同意',
                  ),
                ),
                if (_password.text.isNotEmpty && !_manual)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('记住固定口令'),
                    subtitle: const Text('验证通过后才替换已保存的口令。临时密码请保持关闭'),
                    value: _remember,
                    onChanged: (value) => setState(() => _remember = value),
                  ),
                if (isEdit)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('清除口令，改为请求机主同意'),
                    value: _manual,
                    onChanged: (value) => setState(() => _manual = value),
                  ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _server,
                  decoration: const InputDecoration(labelText: 'ID / 信令服务器 (hbbs)'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? '请输入 hbbs 地址' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _relay,
                  decoration: const InputDecoration(labelText: '中继服务器 (hbbr)', hintText: '留空使用 ID 服务器端口 + 1'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _api,
                  decoration: const InputDecoration(labelText: 'API 服务器（可选，仅用于配置分享）'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _serverKey,
                  decoration: const InputDecoration(
                    labelText: '服务器公钥 (hbbs key)',
                    helperText: '可从 RustDesk 导入，无需交换控制端公钥',
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty) ? '请输入服务器公钥' : null,
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('连接时输入动态验证码'),
                  value: _requireOtp,
                  onChanged: (v) => setState(() => _requireOtp = v),
                ),
                DropdownButtonFormField<String>(
                  initialValue: _route,
                  decoration: const InputDecoration(labelText: '连接路径'),
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('自动 (QUIC 优先，自动回落中继)')),
                    DropdownMenuItem(value: 'direct', child: Text('仅直连')),
                    DropdownMenuItem(value: 'relay', child: Text('强制中继 (hbbr)')),
                    DropdownMenuItem(value: 'tcp', child: Text('强制 TCP 直连')),
                  ],
                  onChanged: (v) => setState(() => _route = v ?? 'auto'),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _saving ? null : () => unawaited(_save()),
                    child: Text(_saving ? '保存中…' : '保存'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
