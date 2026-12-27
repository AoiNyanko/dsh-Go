import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';

/// A single process-scoped capability passed by the local NekoTunnel SDK.
/// It must never enter the saved hosts, pairing, or diagnostics stores.
class NekoBridge {
  NekoBridge._(this.peer, this._base, this._cookie);
  final String peer;
  final Uri _base;
  final DshCookie _cookie;

  static NekoBridge? fromEnvironment() {
    final raw = Platform.environment['NEKO_BRIDGE'];
    if (raw == null) return null;
    final obj = jsonDecode(raw) as Map<String, dynamic>;
    final u = Uri.parse(obj['origin'] as String);
    final name = obj['name'] as String;
    final secret = obj['secret'] as String;
    final peer = obj['peer'] as String;
    if (u.scheme != 'http' ||
        u.host != '127.0.0.1' ||
        !u.hasPort ||
        u.port == 0 ||
        u.userInfo.isNotEmpty ||
        u.path.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment ||
        !RegExp(r'^dsh-auth-neko-[0-9a-f]{20}$').hasMatch(name) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(secret) ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(peer)) {
      throw FormatException('Invalid local NekoTunnel bridge');
    }
    return NekoBridge._(peer, u, DshCookie(name: name, value: secret, authority: u.authority));
  }

  Future<DshClient> connect() => DshClient.connectCarrier(DshHttpCarrier(DshConnection(_base, cookie: _cookie)));
}
