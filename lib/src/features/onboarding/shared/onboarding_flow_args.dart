import 'dart:typed_data';

import '../../../core/input/app_password_input_source.dart';
import '../../../providers/account_provider.dart';
import '../../address_book/models/address_book_contact.dart';
import '../../ledger/services/ledger_account_service.dart';
import '../ledger/ledger_setup_args.dart';
import '../vault/vault_account_scan_controller.dart';
import 'account_persona_draft.dart';

enum SetPasswordFlow {
  create,
  importWallet,
  importKeystone,
  importVault,
  importLedger,
  importWalletLink,
}

class CreateSecretPassphraseArgs {
  const CreateSecretPassphraseArgs({required this.mnemonic, this.persona});

  final String mnemonic;
  final AccountPersona? persona;
}

/// Ephemeral wallet-setup draft passed to the account-personalisation step.
///
/// [pendingPassword] is present only for the first wallet, before password
/// setup has been persisted. It stays in route memory and is intentionally not
/// carried when the user navigates back to the password screen.
class CustomiseAccountArgs {
  const CustomiseAccountArgs({
    required this.setupArgs,
    this.pendingPassword,
    this.passwordInputSource,
  });

  final SetPasswordScreenArgs setupArgs;
  final String? pendingPassword;
  final PasswordInputSourceCandidate? passwordInputSource;

  String get mnemonic => setupArgs.requiredMnemonic;
  SetPasswordFlow get flow => setupArgs.flow;
  bool get configuresPassword => pendingPassword != null;

  String get routePath => switch (flow) {
    SetPasswordFlow.create => '/onboarding/customise-account',
    SetPasswordFlow.importWallet => '/import/customise-account',
    SetPasswordFlow.importKeystone => '/onboarding/keystone/customise-account',
    SetPasswordFlow.importVault => '/onboarding/vault/customise-account',
    SetPasswordFlow.importLedger => '/onboarding/customise-account',
    SetPasswordFlow.importWalletLink => throw StateError(
      'Wallet Link does not use account customisation.',
    ),
  };
}

class ImportSecretPassphraseArgs {
  const ImportSecretPassphraseArgs({
    required this.mnemonic,
    this.bip39Passphrase = '',
  });

  final String mnemonic;
  final String bip39Passphrase;
}

class ImportBirthdayArgs {
  const ImportBirthdayArgs({
    required this.mnemonic,
    this.bip39Passphrase = '',
    this.initialBirthdayHeight,
    this.selectedAdditionalAccountIndices = const [],
  });

  final String mnemonic;
  final String bip39Passphrase;
  final int? initialBirthdayHeight;
  final List<int> selectedAdditionalAccountIndices;
}

class VaultBirthdayArgs {
  const VaultBirthdayArgs({
    required this.draft,
    this.initialBirthdayHeight,
    this.addQuantumSafeTo,
    this.shieldedOnly = false,
    this.fromHome = false,
  });

  final VaultAccountDraft draft;

  /// The account Vizor already has for this QR, when the scan only adds its
  /// Quantum-Safe keys. There is then no birthday or setup step.
  final String? addQuantumSafeTo;

  /// A rescan can add switched shielded keys without a new public receiver.
  final bool shieldedOnly;
  final bool fromHome;

  /// The height confirmed on an earlier visit, restored by Back.
  final int? initialBirthdayHeight;
}

class SetPasswordScreenArgs {
  const SetPasswordScreenArgs._({
    required this.flow,
    this.persona,
    this.mnemonic,
    this.bip39Passphrase = '',
    this.birthdayHeight,
    this.selectedAdditionalAccountIndices = const [],
    this.ledgerAccount,
    this.keystoneAccountName,
    this.keystoneUfvk,
    this.keystoneSeedFingerprint,
    this.keystoneZip32Index,
    this.keystoneNewKeys,
    this.vaultAccountDraft,
    this.walletLinkNetwork,
    this.walletLinkAccounts = const [],
    this.walletLinkContacts = const [],
    this.walletLinkPackageId,
    this.walletLinkCompletionToken,
    this.walletLinkKeyBytes = const [],
  });

  const SetPasswordScreenArgs.create({required String mnemonic})
    : this._(flow: SetPasswordFlow.create, mnemonic: mnemonic);

  /// New accounts defer phrase backup and education until Home. No secret is
  /// generated or carried by the credential route.
  const SetPasswordScreenArgs.createDeferred()
    : this._(flow: SetPasswordFlow.create);

  bool get defersSetup => flow == SetPasswordFlow.create && mnemonic == null;

  const SetPasswordScreenArgs.importWallet({
    required String mnemonic,
    String bip39Passphrase = '',
    required int birthdayHeight,
    List<int> selectedAdditionalAccountIndices = const [],
  }) : this._(
         flow: SetPasswordFlow.importWallet,
         mnemonic: mnemonic,
         bip39Passphrase: bip39Passphrase,
         birthdayHeight: birthdayHeight,
         selectedAdditionalAccountIndices: selectedAdditionalAccountIndices,
       );

  const SetPasswordScreenArgs.importKeystone({
    required String name,
    required String ufvk,
    required List<int> seedFingerprint,
    required int zip32Index,
    required int birthdayHeight,
    Uint8List? newKeys,
  }) : this._(
         flow: SetPasswordFlow.importKeystone,
         birthdayHeight: birthdayHeight,
         keystoneAccountName: name,
         keystoneUfvk: ufvk,
         keystoneSeedFingerprint: seedFingerprint,
         keystoneZip32Index: zip32Index,
         keystoneNewKeys: newKeys,
       );

  const SetPasswordScreenArgs.importVault({
    required VaultAccountDraft draft,
    required int birthdayHeight,
  }) : this._(
         flow: SetPasswordFlow.importVault,
         vaultAccountDraft: draft,
         birthdayHeight: birthdayHeight,
       );

  /// Shared personalised Ledger setup for desktop and mobile.
  const SetPasswordScreenArgs.importLedger({
    required LedgerDeviceAccount account,
    required int birthdayHeight,
  }) : this._(
         flow: SetPasswordFlow.importLedger,
         ledgerAccount: account,
         birthdayHeight: birthdayHeight,
       );

  const SetPasswordScreenArgs.importWalletLink({
    required String network,
    required List<LinkedWalletAccountImport> accounts,
    required List<AddressBookContact> contacts,
    required String packageId,
    required String completionToken,
    required List<int> keyBytes,
  }) : this._(
         flow: SetPasswordFlow.importWalletLink,
         walletLinkNetwork: network,
         walletLinkAccounts: accounts,
         walletLinkContacts: contacts,
         walletLinkPackageId: packageId,
         walletLinkCompletionToken: completionToken,
         walletLinkKeyBytes: keyBytes,
       );

  /// Present only after personalisation. Never serialized into route restoration.
  final AccountPersona? persona;

  SetPasswordScreenArgs withPersona(AccountPersona value) =>
      SetPasswordScreenArgs._(
        flow: flow,
        persona: value,
        mnemonic: mnemonic,
        bip39Passphrase: bip39Passphrase,
        birthdayHeight: birthdayHeight,
        selectedAdditionalAccountIndices: selectedAdditionalAccountIndices,
        ledgerAccount: ledgerAccount,
        keystoneAccountName: keystoneAccountName,
        keystoneUfvk: keystoneUfvk,
        keystoneSeedFingerprint: keystoneSeedFingerprint,
        keystoneZip32Index: keystoneZip32Index,
        keystoneNewKeys: keystoneNewKeys,
        vaultAccountDraft: vaultAccountDraft,
        walletLinkNetwork: walletLinkNetwork,
        walletLinkAccounts: walletLinkAccounts,
        walletLinkContacts: walletLinkContacts,
        walletLinkPackageId: walletLinkPackageId,
        walletLinkCompletionToken: walletLinkCompletionToken,
        walletLinkKeyBytes: walletLinkKeyBytes,
      );

  String get desktopPasswordRoutePath => switch (flow) {
    SetPasswordFlow.create => '/onboarding/set-password',
    SetPasswordFlow.importWallet => '/import/set-password',
    SetPasswordFlow.importKeystone => '/onboarding/keystone/set-password',
    SetPasswordFlow.importVault => '/onboarding/vault/set-password',
    SetPasswordFlow.importLedger => '/onboarding/ledger/set-password',
    SetPasswordFlow.importWalletLink => throw StateError(
      'Wallet Link has its own setup.',
    ),
  };

  String get desktopCustomiseRoutePath => switch (flow) {
    SetPasswordFlow.importLedger => '/onboarding/ledger/customise-account',
    _ => CustomiseAccountArgs(setupArgs: this).routePath,
  };

  final LedgerDeviceAccount? ledgerAccount;
  final SetPasswordFlow flow;
  final String? mnemonic;
  final String bip39Passphrase;
  final int? birthdayHeight;
  final List<int> selectedAdditionalAccountIndices;
  final String? keystoneAccountName;
  final String? keystoneUfvk;
  final List<int>? keystoneSeedFingerprint;
  final int? keystoneZip32Index;

  /// The connect code's new keys, which older firmware leaves out.
  final Uint8List? keystoneNewKeys;
  final VaultAccountDraft? vaultAccountDraft;
  final String? walletLinkNetwork;
  final List<LinkedWalletAccountImport> walletLinkAccounts;
  final List<AddressBookContact> walletLinkContacts;
  final String? walletLinkPackageId;
  final String? walletLinkCompletionToken;
  final List<int> walletLinkKeyBytes;

  bool get isImport => flow == SetPasswordFlow.importWallet;
  bool get isKeystoneImport => flow == SetPasswordFlow.importKeystone;

  int get importBirthdayHeight => birthdayHeight!;
  String get requiredMnemonic => mnemonic!;
  String get requiredKeystoneAccountName => keystoneAccountName!;
  String get requiredKeystoneUfvk => keystoneUfvk!;
  List<int> get requiredKeystoneSeedFingerprint => keystoneSeedFingerprint!;
  int get requiredKeystoneZip32Index => keystoneZip32Index!;
  VaultAccountDraft get requiredVaultAccountDraft => vaultAccountDraft!;
  String get requiredWalletLinkNetwork => walletLinkNetwork!;
  String get requiredWalletLinkPackageId => walletLinkPackageId!;
  String get requiredWalletLinkCompletionToken => walletLinkCompletionToken!;
  List<int> get requiredWalletLinkKeyBytes => walletLinkKeyBytes;

  String get backRoutePath => switch (flow) {
    SetPasswordFlow.create =>
      defersSetup ? '/welcome' : '/onboarding/secret-passphrase',
    SetPasswordFlow.importWallet => '/import/birthday',
    SetPasswordFlow.importKeystone => '/onboarding/keystone/birthday',
    SetPasswordFlow.importVault => '/onboarding/vault/birthday',
    SetPasswordFlow.importLedger => '/onboarding/ledger/birthday',
    SetPasswordFlow.importWalletLink => '/onboarding/link-desktop/contacts',
  };

  Object get backRouteExtra => switch (flow) {
    SetPasswordFlow.create when defersSetup => this,
    SetPasswordFlow.create => CreateSecretPassphraseArgs(
      mnemonic: requiredMnemonic,
      persona: persona,
    ),
    SetPasswordFlow.importWallet => ImportBirthdayArgs(
      mnemonic: requiredMnemonic,
      bip39Passphrase: bip39Passphrase,
      initialBirthdayHeight: importBirthdayHeight,
      selectedAdditionalAccountIndices: selectedAdditionalAccountIndices,
    ),
    SetPasswordFlow.importKeystone => this,
    SetPasswordFlow.importVault => VaultBirthdayArgs(
      draft: requiredVaultAccountDraft,
      initialBirthdayHeight: importBirthdayHeight,
    ),
    SetPasswordFlow.importLedger => LedgerBirthdayArgs(account: ledgerAccount!),
    SetPasswordFlow.importWalletLink => this,
  };
}
