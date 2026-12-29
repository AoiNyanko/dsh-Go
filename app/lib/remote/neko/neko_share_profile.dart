import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'neko_ffi.dart';
import 'neko_invite.dart';
import 'neko_server.dart';

typedef NekoHostCommand = Future<Map<String, dynamic>> Function(Map<String, Object?> command);

/// Dart only reads the public part. The Host owns its private identity and access grants.
class NekoShareProfile {
  NekoShareProfile(this.files, {this.command = NekoFfi.host});
  final String files;
  final NekoHostCommand command;

  static Future<NekoShareProfile> current() async => NekoShareProfile((await getApplicationSupportDirectory()).path);

  String get file => '$files/nekotunnel-host.json';
  String get socket => '$files/runtime/rootfs/opt/dsh-app/nt/share.sock';
  Map<String, String> get args => {'config': file, 'endpoint': socket};

  Future<NekoServer?> load() async {
    if (!await File(file).exists()) return null;
    final reply = await command({'action': 'prepare', ...args});
    return _server(reply);
  }

  NekoServer _server(Map<String, dynamic> reply) {
    if (reply['server_config'] case final String config) return NekoServer.decode(config);
    throw const NekoFfiException('upgrade_required');
  }

  Future<NekoInvite> prepare(NekoServer server) async {
    if (server.routing.requiresRules && (await command({'action': 'capabilities'}))['relay_rules'] != true) {
      throw const NekoFfiException('upgrade_required');
    }
    final params = {...args, 'server_config': server.encode(), ...server.transport};
    // A failed first registration also leaves a profile. Always apply the next
    // edit to that identity before starting, even without reopening the panel.
    if (await File(file).exists()) await command({'action': 'configure', ...params});
    final reply = await command({'action': 'prepare', ...params});
    final profile = _server(reply);
    final key = reply['hostKey'];
    if (key is! String || !NekoServer.validKey(key)) throw const NekoFfiException('upgrade_required');
    return NekoInvite(peer: reply['id'] as String, hostKey: key, server: profile, name: 'Android Harness');
  }
}

String shareProblem(String stage, Object error) {
  if (error is FileSystemException) return '$stage失败 · 无法访问应用私有目录，请检查存储空间和权限';
  if (error is ArgumentError || error is UnsupportedError) return '$stage失败 · 请更新包含匹配原生库的 DSH-Go';
  if (error is NekoFfiException) {
    final message = error.message;
    if (message.contains('already active') || message.contains('stop sharing first')) return '共享进程仍在运行，请先停止共享';
    if (message.contains('different IPC endpoint')) return '共享配置与本机引擎目录不一致，请检查是否迁移了应用数据';
    if (message.contains('admin socket') || message.contains('admin IPC')) return '$stage失败 · 本机管理通道不可用，请重启引擎';
    if (message.contains('upgrade_required') || message.contains('unknown host handle')) return '请更新包含匹配原生库的 DSH-Go';
    if (message.contains('Permission denied') || message.contains('Operation not permitted')) {
      return '$stage失败 · 系统拒绝写入应用私有目录';
    }
    if (message.contains('No space left')) return '$stage失败 · 存储空间不足';
    if (message.contains('server') || message.contains('hbbs') || message.contains('WSS')) {
      return '$stage失败 · 请核对信令、中继、公钥和网关地址';
    }
  }
  // Never surface the raw exception. It may include paths or configuration data.
  return '$stage失败 · 请重试（${error.runtimeType}）';
}
