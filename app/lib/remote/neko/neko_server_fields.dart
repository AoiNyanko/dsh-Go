import 'package:flutter/material.dart';

import 'neko_server.dart';
import 'neko_relay_dialog.dart';

/// The same public server profile is used for outgoing and incoming connections.
class NekoServerEditor {
  final host = TextEditingController();
  final key = TextEditingController();
  final relay = TextEditingController();
  final api = TextEditingController();
  final wss = TextEditingController();
  String ipFamily = 'auto';
  String protocol = 'auto';
  String relayProtocol = 'auto';
  final rules = <NekoRelayRule>[];
  String? _legacyRelay;

  void fill(NekoServer s) {
    host.text = s.host;
    key.text = s.key;
    relay.text = s.routing.mode == 'auto' ? '' : s.relay;
    _legacyRelay = s.routing.mode.isEmpty ? s.relay : null;
    relayProtocol = s.routing.protocol;
    rules
      ..clear()
      ..addAll(s.routing.rules);
    api.text = s.api;
    wss.text = s.wss;
    ipFamily = s.ipFamily;
    protocol = s.protocol;
  }

  NekoServer read() => NekoServer(
    host: host.text,
    relay: relay.text,
    key: key.text,
    api: api.text,
    wss: wss.text,
    ipFamily: ipFamily,
    protocol: protocol,
    routing: NekoRelayPolicy(
      mode: relay.text.trim().isEmpty
          ? 'auto'
          : relay.text == _legacyRelay
          ? ''
          : 'fixed',
      protocol: relayProtocol,
      rules: rules,
    ),
  );

  void dispose() {
    for (final field in [host, key, relay, api, wss]) {
      field.dispose();
    }
  }
}

class NekoServerFields extends StatefulWidget {
  const NekoServerFields({required this.editor, this.onChanged, this.currentRelay = '', super.key});
  final NekoServerEditor editor;
  final VoidCallback? onChanged;
  final String currentRelay;

  @override
  State<NekoServerFields> createState() => _NekoServerFieldsState();
}

class _NekoServerFieldsState extends State<NekoServerFields> {
  Future<void> _editRule([int? index, String relay = '']) async {
    final rules = widget.editor.rules;
    final result = await showDialog<NekoRelayRule>(
      context: context,
      builder: (_) => NekoRelayDialog(rules: rules, index: index, relay: relay),
    );
    if (result == null || !mounted) return;
    setState(() {
      if (index == null) {
        rules.add(result);
      } else {
        rules[index] = result;
      }
    });
    widget.onChanged?.call();
  }

  Widget _input(TextEditingController field, String label, {String? hint, bool required = false}) => TextFormField(
    controller: field,
    keyboardType: TextInputType.url,
    enableSuggestions: false,
    autocorrect: false,
    smartDashesType: SmartDashesType.disabled,
    smartQuotesType: SmartQuotesType.disabled,
    decoration: InputDecoration(labelText: label, hintText: hint),
    validator: required ? (v) => (v == null || v.trim().isEmpty) ? '请填写$label' : null : null,
    onChanged: (_) {
      if (field == widget.editor.relay) widget.editor._legacyRelay = null;
      widget.onChanged?.call();
    },
  );

  @override
  Widget build(BuildContext context) {
    final e = widget.editor;
    final canAdd = e.rules.length < NekoRelayPolicy.maxRules;
    final current = e.rules.indexWhere((r) => r.relay == widget.currentRelay.toLowerCase());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _input(e.host, 'ID / 信令服务器 (hbbs)', required: true),
        const SizedBox(height: 12),
        _input(e.key, '服务器公钥 (hbbs key)', required: true),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 12),
          title: const Text('中继、API 和网络选项'),
          initiallyExpanded:
              e.wss.text.isNotEmpty ||
              e.protocol != 'auto' ||
              e.ipFamily != 'auto' ||
              e.relayProtocol != 'auto' ||
              e.rules.isNotEmpty,
          children: [
            _input(e.relay, '中继服务器 (hbbr)', hint: '留空由 ID 服务器分配'),
            const SizedBox(height: 12),
            _input(e.api, 'API 服务器（可选）', hint: 'https://api.example.org'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey('ip-${e.ipFamily}'),
              initialValue: e.ipFamily,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '地址族'),
              items: const [
                DropdownMenuItem(value: 'auto', child: Text('自动')),
                DropdownMenuItem(value: 'ipv4', child: Text('优先 IPv4')),
                DropdownMenuItem(value: 'ipv6', child: Text('优先 IPv6')),
              ],
              onChanged: (value) {
                setState(() => e.ipFamily = value!);
                widget.onChanged?.call();
              },
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey('transport-${e.protocol}'),
              initialValue: e.protocol,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '传输协议'),
              items: [
                for (final p in NekoServer.protocols)
                  DropdownMenuItem(
                    value: p,
                    child: Text(switch (p) {
                      'auto' => '自动',
                      'webrtc' => 'WebRTC',
                      'wss' => 'WSS 信令 · 仅中继',
                      _ => p.toUpperCase(),
                    }),
                  ),
              ],
              onChanged: (value) {
                setState(() => e.protocol = value!);
                widget.onChanged?.call();
              },
            ),
            const SizedBox(height: 12),
            _input(e.wss, 'WSS 网关（默认 443）', hint: 'wss://gateway.example.org', required: e.protocol == 'wss'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey('relay-${e.relayProtocol}'),
              initialValue: e.relayProtocol,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '中继默认协议'),
              items: [
                const DropdownMenuItem(value: 'auto', child: Text('跟随信令')),
                for (final entry in relayLabels.entries) DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: (value) {
                setState(() => e.relayProtocol = value!);
                widget.onChanged?.call();
              },
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('中继节点规则（${e.rules.length}）'),
              subtitle: const Text('未匹配的节点使用中继默认协议'),
              children: [
                if (widget.currentRelay.isNotEmpty)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('当前连接的中继节点'),
                    subtitle: Text(widget.currentRelay),
                    trailing: const Icon(Icons.edit_outlined),
                    onTap: current != -1
                        ? () => _editRule(current)
                        : canAdd
                        ? () => _editRule(null, widget.currentRelay)
                        : null,
                  ),
                for (final (i, rule) in e.rules.indexed)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(rule.relay),
                    subtitle: Text(rule.url.isEmpty ? relayLabels[rule.protocol]! : rule.url),
                    onTap: () => _editRule(i),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: '移除规则',
                      onPressed: () {
                        setState(() => e.rules.removeAt(i));
                        widget.onChanged?.call();
                      },
                    ),
                  ),
                TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('添加节点规则'),
                  onPressed: canAdd ? _editRule : null,
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
