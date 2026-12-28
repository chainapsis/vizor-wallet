import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/signer_capabilities.dart';

AccountInfo _account(
  String uuid,
  HardwareSignerKind? signer, {
  int? index = 0,
}) => AccountInfo(
  uuid: uuid,
  name: uuid,
  order: 0,
  isHardware: signer != null,
  hardwareSignerKind: signer,
  zip32AccountIndex: index,
);

Set<SignerCapability> _allowed(AccountInfo account, [String network = 'main']) {
  final capabilities = SignerCapabilities.of(account, network: network);
  return SignerCapability.values.where(capabilities.allows).toSet();
}

class _Accounts extends AccountNotifier {
  _Accounts(this.initial);
  final AccountState initial;
  @override
  Future<AccountState> build() async => initial;
}

void main() {
  final every = SignerCapability.values.toSet();

  test('each signer has its own row', () {
    expect(_allowed(_account('s', null)), every);
    expect(
      _allowed(_account('k', HardwareSignerKind.keystone)),
      every.difference({SignerCapability.privateSwap}),
    );
    expect(
      _allowed(_account('l', HardwareSignerKind.ledger)),
      every.difference({
        SignerCapability.privateSwap,
        SignerCapability.ironwoodMigrationPrivate,
      }),
    );
    expect(_allowed(_account('v', HardwareSignerKind.vault)), {
      SignerCapability.ordinarySend,
      SignerCapability.shieldedToQuantumSafe,
      SignerCapability.quantumSafeSend,
      SignerCapability.quantumSafeToTex,
      SignerCapability.transparentShielding,
      SignerCapability.quantumSafeDeposit,
      SignerCapability.quantumSafeToOwnShielded,
      SignerCapability.quantumSafeToOwnTransparent,
      SignerCapability.donation,
      SignerCapability.swapDeposit,
      SignerCapability.privateSwap,
      SignerCapability.giftCard,
      SignerCapability.giftCardBatch,
      SignerCapability.voting,
      SignerCapability.ironwoodMigrationImmediate,
    });
    expect(_allowed(_account('u', HardwareSignerKind.unavailable)), isEmpty);
  });

  test('only a working Vault account is told a feature is coming', () {
    bool coming(AccountInfo account, [String network = 'main']) =>
        SignerCapabilities.of(
          account,
          network: network,
        ).refusal(SignerCapability.walletLinkExport)!.comingToVault;

    final vault = _account('v', HardwareSignerKind.vault);
    expect(coming(vault), isTrue);
    expect(coming(vault, 'regtest'), isFalse);
    expect(coming(_account('v1', HardwareSignerKind.vault, index: 1)), isFalse);
    expect(coming(_account('u', HardwareSignerKind.unavailable)), isFalse);
  });

  test('two Vault accounts keep their own capabilities', () async {
    final first = _account('first', HardwareSignerKind.vault);
    final second = _account('second', HardwareSignerKind.vault);
    final container = ProviderContainer(
      overrides: [
        accountProvider.overrideWith(
          () => _Accounts(
            AccountState(
              accounts: [first, second],
              activeAccountUuid: second.uuid,
            ),
          ),
        ),
        rpcEndpointProvider.overrideWithBuild(
          (_, _) => defaultRpcEndpointConfig('main'),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);

    for (final account in [first, second]) {
      SignerCapabilityException? refusal(SignerCapability capability) =>
          container.read(signerRefusalProvider((account.uuid, capability)));
      expect(refusal(SignerCapability.donation), isNull);
      expect(refusal(SignerCapability.voting), isNull);
    }
    // An account the list does not hold is refused, not let through.
    for (final uuid in ['missing', null]) {
      final refusal = container.read(
        signerRefusalProvider((uuid, SignerCapability.transparentShielding)),
      );
      expect(refusal, isNotNull);
      expect(refusal!.comingToVault, isFalse);
    }
  });
}
