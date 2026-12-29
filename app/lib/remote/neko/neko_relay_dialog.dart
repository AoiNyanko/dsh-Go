import 'package:flutter/material.dart';

import 'neko_server.dart';

const relayLabels = {'tcp': '原生 TCP', 'ws': 'WebSocket · WS', 'wss': 'WSS · 443'};

class NekoRelayDialog extends StatefulWidget {
  const NekoRelayDialog({required this.rules, this.index, this.relay = '', super.key});
  final List<NekoRelayRule> rules;
  final int? index;
  final String relay;

  @override
  State<NekoRelayDialog> createState() => _NekoRelayDialogState();
}

class _NekoRelayDialogState extends State<NekoRelayDialog> {
  final _node = TextEditingController();
  final _url = TextEditingController();
  String _protocol = 'wss';
  String? _error;

  @override
  void initState() {
    super.initState();
    _node.text = widget.relay;
    if (widget.index case final i?) {
      final rule = widget.rules[i];
      _node.text = rule.relay;
      _url.text = rule.url;
      _protocol = rule.url.isEmpty ? rule.protocol : 'custom';
    }
  }

  @override
  void dispose() {
    _node.dispose();
    _url.dispose();
    super.dispose();
  }

  void _save() {
    try {
      final url = _protocol == 'custom' ? _url.text.trim() : '';
      if (_protocol == 'custom' && !url.startsWith('ws://') && !url.startsWith('wss://')) {
        throw const FormatException('请填写 ws:// 或 wss:// 开头的完整地址');
      }
      final rule = NekoRelayRule(
        relay: _node.text,
        protocol: _protocol == 'custom' ? Uri.parse(url).scheme : _protocol,
        url: url,
      );
      if (widget.rules.indexed.any((item) => item.$1 != widget.index && item.$2.relay == rule.relay)) {
        throw const FormatException('此节点已有规则，请编辑原规则');
      }
      Navigator.pop(context, rule);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  Widget _address(TextEditingController field, String label, String hint) => TextField(
    controller: field,
    enableSuggestions: false,
    autocorrect: false,
    keyboardType: TextInputType.url,
    smartDashesType: SmartDashesType.disabled,
    smartQuotesType: SmartQuotesType.disabled,
    decoration: InputDecoration(labelText: label, hintText: hint),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.index == null ? '添加中继节点规则' : '编辑中继节点规则'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _address(_node, '匹配的中继节点', 'relay.example.org:21117'),
          const SizedBox(height: 8),
          const Text('填写分配的节点地址，省略端口时按 21117 匹配。'),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _protocol,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '此节点的协议'),
            items: [
              for (final entry in relayLabels.entries) DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              const DropdownMenuItem(value: 'custom', child: Text('自定义 WebSocket 地址')),
            ],
            onChanged: (value) => setState(() {
              _protocol = value!;
              _error = null;
            }),
          ),
          const SizedBox(height: 8),
          switch (_protocol) {
            'ws' => const Text('使用节点端口加 2，默认为 21119。WS 外层不使用 TLS。'),
            'wss' => const Text('使用此节点的 443 端口及 /ws/relay 路径，校验证书。'),
            'custom' => _address(_url, 'WebSocket 地址', 'wss://gateway.example.org:8443/ws/relay'),
            _ => const Text('直接连接原生中继端口。'),
          },
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: _save, child: const Text('确定')),
    ],
  );
}
