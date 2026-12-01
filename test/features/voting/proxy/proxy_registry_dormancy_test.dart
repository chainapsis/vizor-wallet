import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/proxy_delegation_feature_config.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_registry_client.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_cache_provider.dart';
import 'package:zcash_wallet/src/services/voting/voting_file_cache.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('proxy-registry-dormancy-');
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  /// A container whose registry state lives under [root], with the dormant
  /// flag [enabled].
  ProviderContainer container({required bool enabled}) {
    final container = ProviderContainer(
      overrides: [
        proxyDelegationFeatureEnabledProvider.overrideWithValue(enabled),
        votingFileCacheProvider.overrideWithValue(
          VotingFileCache(directory: () async => root),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('deletion clears the stored state only while the flag is on', () async {
    final stored = File(
      '${root.path}/$kProxyRegistryCacheFolder/main/registry-cache.json',
    );
    await stored.parent.create(recursive: true);
    await stored.writeAsString('');

    await container(enabled: false).read(proxyRegistryDeletionProvider)();
    expect(await stored.exists(), isTrue);

    await container(enabled: true).read(proxyRegistryDeletionProvider)();
    expect(
      Directory('${root.path}/$kProxyRegistryCacheFolder').existsSync(),
      isFalse,
    );
  });

  test(
    'wallet reset wipes the registry state with the voting caches',
    () async {
      final stored = File(
        '${root.path}/zcash_wallet.db.voting-cache/'
        '$kProxyRegistryCacheFolder/main/registry-cache.json',
      );
      await stored.parent.create(recursive: true);
      await stored.writeAsString('');
      await clearVotingCachesForReset(
        resolveSupportDirectory: () async => root,
      );
      expect(await stored.exists(), isFalse);
    },
  );
}
