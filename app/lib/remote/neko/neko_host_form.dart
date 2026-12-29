import 'dart:async';
import 'dart:io';

import '../../ui/share/qr_code.dart';
import '../../ui/remote/pairing_page.dart' show pairingScannerProvider;
import '../../ui/remote/neko_tools.dart';
import 'neko_invite.dart';
import 'neko_server.dart';
import 'neko_server_fields.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../ui/shell/page_frame.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import 'neko_host_config.dart';
import 'neko_host_link.dart';

class NekoHostFormPage extends ConsumerStatefulWidget {
  const NekoHostFormPage({super.key, this.existing, this.invite, this.initialServer, this.connectOnSave = false});
  final NekoHostConfig? existing;
  final NekoInvite? invite;
  final NekoServer? initialServer;
  final bool connectOnSave;

  @override
  ConsumerState<NekoHostFormPage> createState() => _NekoHostFormPageState();
}

class _NekoHostFormPageState extends ConsumerState<NekoHostFormPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _peerId;
  late final TextEditingController _password;
  final _server = NekoServerEditor();
  String _pin = '';
  final Set<String> _lend = {};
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
    if (e != null) {
      _server.fill(e.serverConfig);
      _pin = e.hostKey;
      _lend.addAll(e.lend);
    }
    if (widget.invite case final invite?) _acceptInvite(invite);
    if (widget.initialServer case final server?) _server.fill(server);
    _requireOtp = e?.requireOtp ?? false;
    _route = e?.route ?? 'auto';
  }

  @override
  void dispose() {
    _name.dispose();
    _peerId.dispose();
    _password.dispose();
    _server.dispose();
    super.dispose();
  }

  void _message(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void _acceptInvite(NekoInvite invite) {
    _server.fill(invite.server);
    _peerId.text = invite.peer;
    if (invite.name.isNotEmpty) _name.text = invite.name;
    _pin = invite.hostKey;
    _password.clear();
    _remember = false;
    _lend.clear();
  }

  Future<void> _import({bool scan = false}) async {
    final text = scan
        ? await Navigator.of(context).push<String>(
            MaterialPageRoute(
              builder: (context) => Scaffold(
                appBar: AppBar(title: const Text('扫描配对码或服务器配置')),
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
      if (NekoInvite.matches(text)) {
        final invite = NekoInvite.decode(text);
        setState(() => _acceptInvite(invite));
        _message('请核对设备 ID 和公钥，保存后再申请连接');
      } else {
        final server = NekoServer.decode(text);
        setState(() => _server.fill(server));
        _message('已填入服务器配置，请核对来源和公钥后保存');
      }
    } on FormatException {
      _message('无法识别配置，请使用 NekoTunnel 配对码或 RustDesk 服务器配置');
    }
  }

  Future<void> _share() async {
    final String data;
    try {
      data = _server.read().encode();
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
              if (QrCode.versionFor(data.length + 7, QrEcc.medium) != null)
                FittedBox(child: QrCodeView(data: 'config=$data', size: 260, quietZone: 4))
              else
                const Text('配置较长，请复制配置'),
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
      final server = _server.read();
      final old = widget.existing;
      if (old != null) {
        final stored = ref.read(nekoHostsProvider).byId(old.id);
        if (stored == null || stored.hostKey != old.hostKey || stored.connectionKey != old.connectionKey) {
          throw const FormatException('设备信息已更新，请重新打开编辑面板');
        }
      }
      final peer = _peerId.text.trim().replaceAll(' ', '');
      // A different endpoint must not inherit the previous device's credentials or drafts.
      final replaced =
          old != null &&
          (old.serverKey != server.key ||
              old.peerId != peer ||
              old.server != server.host ||
              old.hostKey.isNotEmpty && old.hostKey != _pin);
      if (_route == 'direct' && server.protocol == 'wss') throw const FormatException('WSS 信令需要允许中继');
      if (_route == 'relay' && ['quic', 'kcp', 'webrtc'].contains(server.protocol)) {
        throw const FormatException('强制中继不能与仅直连协议同时使用');
      }
      if (_route == 'tcp' && !['auto', 'tcp'].contains(server.protocol)) throw const FormatException('请核对 TCP 直连和传输协议');
      final id = old == null || replaced ? DateTime.now().microsecondsSinceEpoch.toString() : old.id;
      final cfg = NekoHostConfig(
        id: id,
        name: _name.text.trim(),
        peerId: peer,
        server: server.host,
        relay: server.relay,
        serverKey: server.key,
        api: server.api,
        hostKey: _pin,
        ipFamily: server.ipFamily,
        protocol: server.protocol,
        routing: server.routing,
        wss: server.wss,
        lend: replaced ? const [] : _lend.toList(),
        service: old?.service ?? 'harness',
        requireOtp: _requireOtp,
        route: _route,
      );
      final hosts = ref.read(nekoHostsProvider.notifier);
      final password = _manual
          ? ''
          : _password.text.isEmpty
          ? null
          : _password.text;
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
    final host = isEdit ? HostRef.neko(widget.existing!.id) : null;
    final link = host != null && ref.watch(hostLinkStatusProvider(host)).value?.isConnected == true
        ? ref.read(hostLinkProvider(host))
        : null;
    final relay = link is NekoHostLink ? link.bridge?.relayServer : null;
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
                  enableSuggestions: false,
                  autocorrect: false,
                  onChanged: (_) {
                    final original = widget.existing;
                    final same = original != null && _peerId.text.trim().replaceAll(' ', '') == original.peerId;
                    setState(() {
                      _pin = same ? original.hostKey : '';
                      _lend.clear();
                    });
                  },
                  decoration: const InputDecoration(labelText: 'RustDesk 设备 ID', hintText: '远程主机 ID'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? '请输入设备 ID' : null,
                ),
                if (_pin.isNotEmpty)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('被控端设备公钥'),
                    subtitle: SelectableText(_pin),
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
                NekoServerFields(editor: _server, currentRelay: relay ?? ''),
                NekoLendEditor(selection: _lend),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('连接时输入动态验证码'),
                  value: _requireOtp,
                  onChanged: (v) => setState(() => _requireOtp = v),
                ),
                DropdownButtonFormField<String>(
                  initialValue: _route,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '连接路径'),
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('自动')),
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
                    child: Text(
                      _saving
                          ? '保存中…'
                          : widget.connectOnSave
                          ? '保存并连接'
                          : '保存',
                    ),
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
