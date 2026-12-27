import 'package:dsh_app/remote/neko/mode.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a connecting tunnel window never falls back to the local Hive', () {
    final scope = ProviderContainer(
      overrides: [
        nekoPeerProvider.overrideWithValue('sample'),
        activeHostProvider.overrideWithBuild((ref, notifier) => const HostRef.computer('neko-sample')),
        activeConnectionProvider.overrideWithValue(const AsyncLoading<HostConnection?>()),
      ],
    );
    addTearDown(scope.dispose);
    expect(scope.read(hiveSourcesProvider), isEmpty);
    expect(scope.read(hiveProvider).rooms, isEmpty);
    expect(scope.read(hiveNearProvider).rooms, isEmpty);
  });
}
