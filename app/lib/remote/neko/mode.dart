import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/connection_state.dart';

final nekoPeerProvider = Provider<String?>((ref) => null);

final nekoOnlineProvider = StreamProvider.autoDispose<bool>((ref) async* {
  final client = ref.watch(activeConnectionProvider).value?.client;
  if (client == null) {
    yield false;
    return;
  }
  yield client.mux.state == DshConnectionState.connected;
  yield* client.mux.states.map((state) => state == DshConnectionState.connected);
});
