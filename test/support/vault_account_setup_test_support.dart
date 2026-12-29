import 'dart:typed_data';

import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/network_privacy.dart' as privacy;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

class VaultSetupSecurity extends AppSecurityNotifier {
  VaultSetupSecurity(this.configured);
  final bool configured;
  String? prepared;
  int commits = 0;
  @override
  AppSecurityState build() => AppSecurityState(
    isPasswordConfigured: configured,
    isUnlocked: configured,
  );
  @override
  Future<void> preparePasswordSetup(String password) async {
    prepared = password;
  }

  @override
  Future<void> completePasswordSetup() async {
    commits++;
    state = const AppSecurityState(
      isPasswordConfigured: true,
      isUnlocked: true,
    );
  }

  @override
  Future<void> finishPasswordSetupAfterFailure({
    required bool accountMayExist,
  }) async {}
}

class VaultSetupAccounts extends AccountNotifier {
  VaultSetupAccounts(this.security);
  final VaultSetupSecurity security;
  int calls = 0;
  String? name;
  String? network;
  int? height;
  Uint8List? bytes;
  @override
  Future<AccountState> build() async => const AccountState();
  @override
  Future<void> importVaultAccount({
    required String name,
    required Uint8List canonicalBytes,
    required String walletNetwork,
    required int birthdayHeight,
    String profilePictureId = kDefaultProfilePictureId,
  }) async {
    if (!security.configured && security.prepared == null) {
      throw StateError('Credentials were not prepared.');
    }
    calls++;
    this.name = name;
    network = walletNetwork;
    height = birthdayHeight;
    bytes = Uint8List.fromList(canonicalBytes);
  }
}

class VaultSetupIdleSync extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();
  @override
  bool needsPauseForWalletMutation() => false;
}

class VaultSetupMetadataApi implements RustLibApi {
  @override
  Future<privacy.ImportBirthdayMetadata>
  crateApiNetworkPrivacyGetImportBirthdayMetadata({
    required String lightwalletdUrl,
    required bool useMainnetFastPath,
  }) async => privacy.ImportBirthdayMetadata(
    saplingActivationHeight: BigInt.from(280000),
    saplingActivationTime: 1540000000,
    tipHeight: BigInt.from(4000000),
    tipTime: 1770000000,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
