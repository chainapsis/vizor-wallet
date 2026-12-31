// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get aboutBuiltByBody =>
      'We built Keplr, the wallet used by millions across Cosmos, Ethereum, and Bitcoin. Vizor is our take on what a Zcash wallet should feel like.';

  @override
  String get aboutBuiltByHeading => 'Built by the Keplr team';

  @override
  String get aboutLegalPlaceholderBody =>
      'Unlike Bitcoin or Ethereum, shielded Zcash transactions hide the sender, recipient, and amount.';

  @override
  String get aboutLegalPlaceholderHeading =>
      'From the team that brought you Keplr Wallet.';

  @override
  String aboutLinkSemantics(String label) {
    return '$label link';
  }

  @override
  String get aboutOpenGithub => 'Open Vizor GitHub';

  @override
  String get aboutOpenSourceBody =>
      'Vizor is Apache licensed. Your keys stay on your device.\nWe don\'t see your balances or your transactions.';

  @override
  String get aboutOpenSourceHeading => 'Open source, self-custodied';

  @override
  String get aboutOpenWebsite => 'Open Vizor website';

  @override
  String get aboutShieldedBody =>
      'Vizor is built around shielded transactions, where the sender, recipient, and amount stay private. Transparent Zcash works too, but private is the default.';

  @override
  String get aboutShieldedHeading => 'Designed for shielded Zcash';

  @override
  String get aboutTermsTitle => 'Terms of Usage';

  @override
  String get aboutTitle => 'About Vizor Wallet';

  @override
  String aboutVersionLabel(String version) {
    return 'Version: $version Public Beta';
  }

  @override
  String get aboutWebsite => 'Website';

  @override
  String get accountNameLabel => 'Account name';

  @override
  String get accountNameRequired => 'Enter a name.';

  @override
  String get accountNameTooLong => 'Name can be up to 20 characters.';

  @override
  String get accountsActionsLabel => 'Account actions';

  @override
  String get accountsAddressLoadFailed => 'Couldn\'t load the account address';

  @override
  String get accountsClearName => 'Clear account name';

  @override
  String get accountsCurrent => 'Current';

  @override
  String get accountsEdit => 'Edit account';

  @override
  String get accountsEditFailed => 'Couldn\'t update account.';

  @override
  String get accountsEditNameHint => '1-20 characters';

  @override
  String get accountsManage => 'Manage accounts';

  @override
  String accountsOptionsFor(String name) {
    return 'Account options for $name';
  }

  @override
  String get accountsOther => 'Other';

  @override
  String get accountsOtherAccounts => 'Other accounts';

  @override
  String get accountsRemovalPasscodeRemoveSubtitle =>
      'Enter your passcode to remove this account.';

  @override
  String get accountsRemovalPasscodeResetSubtitle =>
      'Enter your passcode to reset Vizor.';

  @override
  String get accountsRemovalRemoveBiometricReason => 'Confirm account removal';

  @override
  String get accountsRemovalResetBiometricReason => 'Confirm wallet reset';

  @override
  String get accountsRemove => 'Remove account';

  @override
  String get accountsRemoveBackupWarning =>
      'If you haven’t backed up this account’s secret passphrase, you can’t recover its funds after removal.';

  @override
  String accountsRemoveBlockedByGiftCards(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'This account is receiving $count gift cards. Wait for them to finish before removing this account.',
      one:
          'This account is receiving a gift card. Wait for it to finish before removing this account.',
    );
    return '$_temp0';
  }

  @override
  String accountsRemoveBlockedBySwaps(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'This account has $count active swaps. Complete or remove them from swap activity before removing this account.',
      one:
          'This account has 1 active swap. Complete or remove them from swap activity before removing this account.',
    );
    return '$_temp0';
  }

  @override
  String get accountsRemoveBody =>
      'Removing this account deletes its local data from Vizor. Make sure you can re-import it before continuing.';

  @override
  String get accountsRemoveCheckingGiftCards =>
      'Checking this account for incoming gift cards before removal.';

  @override
  String get accountsRemoveCheckingPassword => 'Checking password...';

  @override
  String get accountsRemoveCheckingSwaps =>
      'Checking this account for active swaps before removal.';

  @override
  String get accountsRemoveFailed => 'Couldn\'t remove account.';

  @override
  String get accountsRemoveFailedToast => 'Couldn\'t remove the account';

  @override
  String get accountsRemoveGiftCardsCheckFailed =>
      'Couldn\'t check this account for incoming gift cards. Try again before removing it.';

  @override
  String get accountsRemoveGiftCardsMoreFunded =>
      'More gift card links were funded. Review the warning and confirm again.';

  @override
  String get accountsRemoveGiftCardsRecheckFailed =>
      'Couldn\'t recheck gift card links. Review the warning and confirm again.';

  @override
  String get accountsRemoveMigrationBody =>
      'This account\'s migration will no longer continue in Vizor. Transactions already submitted to the Zcash network may still complete. After re-importing, let the account fully sync before starting migration again.';

  @override
  String get accountsRemoveModalBody =>
      'Are you sure you want to remove this account? This action can\'t be reverted.\nYou will have to re-import your account.';

  @override
  String get accountsRemovePasswordHint => 'Enter your password';

  @override
  String get accountsRemoveStoppingSync => 'Stopping sync...';

  @override
  String get accountsRemoveSwapsCheckFailed =>
      'Couldn\'t check this account for active swaps. Try again before removing it.';

  @override
  String get accountsRemoveWaitForGiftCards =>
      'Wait for incoming gift cards to finish before deleting this account.';

  @override
  String get accountsRemoving => 'Removing account...';

  @override
  String get accountsResetBody =>
      'Resetting Vizor deletes every account and all local wallet data. Make sure you can re-import your accounts before continuing.';

  @override
  String get accountsResetFailed => 'Couldn\'t reset Vizor.';

  @override
  String get accountsResetFailedToast => 'Couldn\'t reset Vizor';

  @override
  String get accountsResetMigrationBody =>
      'Resetting Vizor stops migrations on this device and deletes every account and all local wallet data. Transactions already submitted to the Zcash network may still complete. After re-importing, let each account fully sync before starting migration again.';

  @override
  String get accountsResetModalBody =>
      'Removing this account will completely reset the Vizor app. This means deleting all accounts and requiring you to import accounts again.\nUnshared gift card links will also be permanently lost.\nThis cannot be undone.';

  @override
  String get accountsResetting => 'Resetting...';

  @override
  String get accountsSaveEdits => 'Save edits';

  @override
  String get accountsSaveFailed => 'Couldn\'t save the account changes';

  @override
  String get accountsSendFailed => 'Send couldn\'t be started';

  @override
  String get accountsTitle => 'Accounts';

  @override
  String get accountsUpdatePicture => 'Update picture';

  @override
  String get accountsViewSecretPhrase => 'Show secret phrase';

  @override
  String get accountsViewViewingKey => 'Show viewing key';

  @override
  String get activityAddAddressToContacts => 'Add address to contacts';

  @override
  String get activityAddressUnified => 'Unified address';

  @override
  String get activityBalanceFromOrchard => 'From Orchard balance';

  @override
  String get activityBalanceFromShielded => 'From shielded balance';

  @override
  String get activityBalanceFromTransparent => 'From transparent balance';

  @override
  String get activityBalanceFromVault => 'From post-quantum vault';

  @override
  String get activityBalanceIronwood => 'Ironwood balance';

  @override
  String get activityBalanceOrchard => 'Orchard balance';

  @override
  String get activityBalanceSapling => 'Sapling balance';

  @override
  String get activityBalanceTransparent => 'Transparent balance';

  @override
  String get activityConsolidationCheck => 'Check status before retrying';

  @override
  String activityConsolidationCombined(int count) {
    return '$count notes combined';
  }

  @override
  String activityConsolidationConfirmations(int current, int total) {
    return '$current of $total confirmations';
  }

  @override
  String get activityConsolidationInputs => 'Notes combined';

  @override
  String get activityConsolidationUnknown => 'Submission unknown';

  @override
  String get activityDetailsGaveUp => 'Couldn\'t be looked up privately';

  @override
  String get activityDetailsLoadFailed => 'Failed — try again';

  @override
  String get activityDetailsLoadPublicly => 'Load publicly';

  @override
  String get activityDetailsLoadPubliclyLabel => 'Full details';

  @override
  String get activityDetailsLoading => 'Loading…';

  @override
  String get activityDetailsNotCovered => 'Not available in private mode';

  @override
  String get activityDetailsOmittedLabel => 'Not shown';

  @override
  String get activityDetailsOutputsLabel => 'Transaction outputs';

  @override
  String get activityDetailsOutputsUnattributed => 'Recipient not confirmed';

  @override
  String get activityDetailsUnavailable =>
      'Details unavailable — will update when the service is reachable';

  @override
  String get activityDetailsUnknownRecipient => 'Unknown recipient';

  @override
  String get activityEtaFunding => 'Est. 2–6 min';

  @override
  String get activityEtaNu7 => 'Est. under 1 min';

  @override
  String get activityEtaNu7Funding => 'Est. 1–2 min';

  @override
  String get activityEtaStandard => 'Est. 1–3 min';

  @override
  String get activityEtaTakingLonger => 'Taking longer';

  @override
  String get activityFeedEmpty => 'No activity yet';

  @override
  String get activityFeedRetry => 'Retry loading activity';

  @override
  String activityGiftBatchBreakdown(
    String cards,
    String fees,
    String feeLabel,
    String fee,
  ) {
    return 'Cards $cards ZEC · Redeem fees $fees ZEC · $feeLabel $fee';
  }

  @override
  String get activityGiftCreated => 'Created a gift card';

  @override
  String activityGiftCreatedMany(int count) {
    return 'Created $count gift cards';
  }

  @override
  String get activityGiftCreating => 'Creating a card';

  @override
  String activityGiftCreatingMany(int count) {
    return 'Creating $count cards';
  }

  @override
  String get activityGiftCreationFailed => 'Gift card creation failed';

  @override
  String get activityGiftGroupFailed => 'Gift card group failed';

  @override
  String get activityGiftRedeemed => 'Redeemed a gift card';

  @override
  String get activityGiftRedeeming => 'Redeeming a card';

  @override
  String get activityGiftRedemptionFailed => 'Gift card redemption failed';

  @override
  String get activityGiftStatusRedeemed => 'Redeemed';

  @override
  String get activityGiftStatusRedeeming => 'Redeeming…';

  @override
  String get activityGiftTotalPlanned => 'Planned total';

  @override
  String get activityGiftTotalSpent => 'Total spent';

  @override
  String get activityGiftTotalSubmitted => 'Submitted total';

  @override
  String get activityHybrid => 'PQ encrypted';

  @override
  String get activityLoadFailedDesktop => 'Activity could not be loaded.';

  @override
  String get activityLoadFailedMobile =>
      'Couldn\'t load activity. Try again in a moment.';

  @override
  String get activityOmissionLaterOutputs => 'outputs after the second';

  @override
  String activityOmissionMoreOutputs(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count more outputs',
      one: '1 more output',
    );
    return '$_temp0';
  }

  @override
  String get activityOmissionOutputAddress => 'an output address';

  @override
  String get activityPayFromShielded => 'from shielded ZEC';

  @override
  String activityPayFromShieldedOnChain(String network) {
    return 'from shielded ZEC · $network';
  }

  @override
  String get activityPayIncomplete => 'Payment incomplete';

  @override
  String get activityPayPaid => 'Paid';

  @override
  String get activityPayPaying => 'Paying ...';

  @override
  String get activityPoolMixed => 'Mixed';

  @override
  String get activityPrivateCheckNotice =>
      'Checking details privately. Amounts may still change.';

  @override
  String get activityPrivateCheckStopLegacyDiscrepancy =>
      'Earlier public records don\'t match private recovery.';

  @override
  String get activityPrivateCheckStopOptOutUnfinished =>
      'Turning off Private queries didn\'t finish.';

  @override
  String get activityPrivateCheckStopQuarantined =>
      'Private recovery found conflicting records for this account.';

  @override
  String get activityPublicLookupBody =>
      'Vizor will ask the server for this one transaction to show what private lookups leave out.';

  @override
  String get activityPublicLookupTitle => 'Load details publicly?';

  @override
  String get activityPublicLookupWarning =>
      'The server learns that this wallet is interested in this transaction, and without Tor, your IP address.';

  @override
  String get activityReceiptAmountMigrated => 'Amount migrated';

  @override
  String get activityReceiptCardFee => 'Card fee';

  @override
  String get activityReceiptCheckStoppedHelp =>
      'Vizor stopped checking this transaction privately before it finished. The amount shown may change.';

  @override
  String get activityReceiptCheckingPrivately => 'Checking privately';

  @override
  String get activityReceiptCheckingPrivatelyHelp =>
      'A transaction can also involve your transparent funds. Vizor is still checking this one privately, and the check finishes on its own. The amount shown may change.';

  @override
  String get activityReceiptConfirmations => 'Confirmations';

  @override
  String activityReceiptConfirmationsProgress(String count, String required) {
    return '$count of $required';
  }

  @override
  String get activityReceiptDetails => 'Details';

  @override
  String get activityReceiptDetailsIncomplete => 'Details incomplete';

  @override
  String get activityReceiptDetailsIncompleteHelp =>
      'Some details of this transaction, such as its recipients, memos, or fee, are not known yet. The amount shown may change.';

  @override
  String get activityReceiptDetailsSettledHelp =>
      'Private queries can\'t work out every detail of this transaction, so some stay unknown. The amount shown is how much this account\'s balance changed.';

  @override
  String get activityReceiptEstimatedNetworkFee => 'Estimated network fee';

  @override
  String get activityReceiptFrom => 'From';

  @override
  String get activityReceiptIncomplete => 'Incomplete';

  @override
  String get activityReceiptLoadFailed => 'Transaction could not be loaded.';

  @override
  String get activityReceiptLoading => 'Loading transaction…';

  @override
  String get activityReceiptNetChange => 'Net change';

  @override
  String get activityReceiptOutput => 'Output';

  @override
  String get activityReceiptRecipient => 'Recipient';

  @override
  String get activityReceiptRefreshFailed =>
      'Latest transaction status could not be refreshed.';

  @override
  String get activityReceiptStatus => 'Status';

  @override
  String get activityReceiptUnattributedFeeHelp =>
      'Total fee for this transaction. Your account\'s share of this fee is unknown.';

  @override
  String get activityRowCheckingPrivately => 'Checking privately';

  @override
  String activityRowToday(String time) {
    return 'Today, $time';
  }

  @override
  String get activityRowWaitingForConnection => 'Waiting for connection';

  @override
  String activityRowYesterday(String time) {
    return 'Yesterday, $time';
  }

  @override
  String get activitySectionEarlier => 'Earlier';

  @override
  String get activitySectionThisWeek => 'This week';

  @override
  String get activitySenderShielded => 'Shielded sender';

  @override
  String get activitySenderUnknown => 'Unknown sender';

  @override
  String get activityStatusFailedFundsReturned => 'Failed, funds returned';

  @override
  String get activityStatusIncompleteDeposit => 'Incomplete deposit';

  @override
  String activitySwapAssetOnChain(String symbol, String chain) {
    return '$symbol on $chain';
  }

  @override
  String activitySwapDeliveredAsset(String symbol) {
    return 'Delivered $symbol';
  }

  @override
  String activitySwapMinutesAgo(int minutes) {
    return '${minutes}m ago';
  }

  @override
  String activitySwapReceivedAsset(String symbol) {
    return 'Received $symbol';
  }

  @override
  String activitySwapStep(int current, int total) {
    return '$current/$total In progress';
  }

  @override
  String get activitySwapSwapped => 'Swapped';

  @override
  String get activitySwapSwapping => 'Swapping...';

  @override
  String get activitySwapTimeout => 'Timeout';

  @override
  String get activitySwapTitle => 'Swap';

  @override
  String get activityTitleConsolidated => 'Notes consolidated';

  @override
  String get activityTitleConsolidatingVerb => 'Consolidating notes';

  @override
  String get activityTitleMigrated => 'Migrated to Ironwood';

  @override
  String get activityTitleMigratingVerb => 'Migrating to Ironwood';

  @override
  String get activityTitleMigrationFailed => 'Migration failed';

  @override
  String get activityTitleReceiveFailed => 'Receive failed';

  @override
  String get activityTitleReceiveInProgress => 'Receive in progress...';

  @override
  String get activityTitleReceiveZecFailed => 'Receive ZEC failed';

  @override
  String get activityTitleReceivedSuccessfully => 'Received successfully';

  @override
  String get activityTitleReceivedZec => 'Received ZEC';

  @override
  String get activityTitleReceiving => 'Receiving...';

  @override
  String get activityTitleReceivingVerb => 'Receiving';

  @override
  String get activityTitleReceivingZec => 'Receiving ZEC...';

  @override
  String get activityTitleSendZecFailed => 'Send ZEC failed';

  @override
  String get activityTitleSendingVerb => 'Sending';

  @override
  String get activityTitleSendingZec => 'Sending ZEC...';

  @override
  String get activityTitleSent => 'Sent';

  @override
  String get activityTitleSentZec => 'Sent ZEC';

  @override
  String get activityTitleShielded => 'Shielded';

  @override
  String get activityTitleShieldingFailed => 'Shielding failed';

  @override
  String get activityTitleShieldingInProgress => 'Shielding in progress...';

  @override
  String get activityTitleShieldingVerb => 'Shielding';

  @override
  String get activityTitleTransaction => 'Transaction';

  @override
  String get activityVaultDepositFailed => 'Deposit failed';

  @override
  String get activityVaultDepositReceipt => 'Deposited to post-quantum vault';

  @override
  String get activityVaultDeposited => 'Deposited to vault';

  @override
  String get activityVaultDepositing => 'Depositing to vault...';

  @override
  String get activityVaultWithdrawalFailed => 'Withdrawal failed';

  @override
  String get activityVaultWithdrawalReceipt =>
      'Withdrawn from post-quantum vault';

  @override
  String get activityVaultWithdrawing => 'Withdrawing from vault...';

  @override
  String get activityVaultWithdrawn => 'Withdrawn from vault';

  @override
  String get addressBookAddContact => 'Add contact';

  @override
  String get addressBookAddressHintDesktop => 'Add address';

  @override
  String get addressBookAddressHintMobile => 'Add an address';

  @override
  String get addressBookAddressLabel => 'Address';

  @override
  String get addressBookAddressMissing => 'Add an address';

  @override
  String get addressBookClearAddress => 'Clear address';

  @override
  String get addressBookClearName => 'Clear name';

  @override
  String get addressBookClearSearch => 'Clear search';

  @override
  String addressBookContactActions(String label) {
    return '$label actions';
  }

  @override
  String get addressBookEditContact => 'Edit contact';

  @override
  String get addressBookEmptyBody => 'Add your first contact to get started.';

  @override
  String get addressBookEmptyTitle => 'No contacts yet';

  @override
  String get addressBookInvalidBitcoin => 'Invalid Bitcoin address';

  @override
  String get addressBookInvalidEvm => 'Invalid EVM address';

  @override
  String get addressBookInvalidNear => 'Invalid NEAR address';

  @override
  String addressBookInvalidNetworkAddress(String network) {
    return 'Invalid $network address';
  }

  @override
  String get addressBookInvalidSolana => 'Invalid Solana address';

  @override
  String get addressBookInvalidZcash => 'Invalid Zcash address';

  @override
  String get addressBookLabelLength => 'Use 1-20 characters';

  @override
  String get addressBookLabelMissing => 'Add a label';

  @override
  String get addressBookLoadFailed =>
      'Couldn\'t load your contacts. Try again, or contact support if this keeps happening.';

  @override
  String get addressBookNameHint => 'Add a name';

  @override
  String get addressBookNameLabel => 'Name';

  @override
  String get addressBookNearSuffixWarning =>
      'NEAR accounts usually end in .near — double-check this address';

  @override
  String get addressBookNetworkLabel => 'Network';

  @override
  String get addressBookNoNetworks => 'No networks found';

  @override
  String get addressBookNoResultsBody => 'Try to modify your search';

  @override
  String get addressBookNoResultsTitle => 'No contacts were found';

  @override
  String get addressBookPickerClose => 'Close contacts';

  @override
  String get addressBookPickerEmptyTitle => 'No contacts found';

  @override
  String get addressBookPickerLoadFailed =>
      'Couldn\'t load contacts. Try again.';

  @override
  String get addressBookPickerSearchHint => 'Search contacts';

  @override
  String addressBookRemoveBody(String label) {
    return '$label will be removed from your contacts.';
  }

  @override
  String get addressBookRemoveBodyUnknown => 'This contact will be removed.';

  @override
  String addressBookRemoveConfirmBody(String label) {
    return '\"$label\" will be removed from your contacts. This does not affect any past transactions.';
  }

  @override
  String get addressBookRemoveConfirmTitle => 'Remove contact?';

  @override
  String get addressBookRemoveContact => 'Remove contact';

  @override
  String get addressBookRemoveFailed => 'Couldn\'t remove contact. Try again.';

  @override
  String get addressBookRemoveFailedMobile =>
      'Couldn\'t remove the contact. Please try again.';

  @override
  String get addressBookSaveFailed => 'Couldn\'t save contact. Try again.';

  @override
  String get addressBookSaveFailedMobile =>
      'Couldn\'t save the contact. Please try again.';

  @override
  String get addressBookScanAddressQr => 'Scan address QR';

  @override
  String addressBookScanQrTitle(String network) {
    return 'Scan $network QR code';
  }

  @override
  String get addressBookSearch => 'Search';

  @override
  String get addressBookSearchHint => 'Search for label or network';

  @override
  String get addressBookSearchNetwork => 'Search network';

  @override
  String get addressBookSelectNetwork => 'Select network';

  @override
  String get addressScanAddressCameraNeeded =>
      'Address QR scanning needs a camera on this device.';

  @override
  String addressScanCameraDefaultSuffix(String name) {
    return '$name (Default)';
  }

  @override
  String get addressScanCameraNeeded =>
      'QR scanning needs a camera on this device.';

  @override
  String get addressScanCameraOff =>
      'Camera access is off. Allow it in Settings to scan addresses.';

  @override
  String get addressScanCameraOpenFailed =>
      'Couldn\'t open the camera. Close other apps using it.';

  @override
  String get addressScanCameraRequired =>
      'Address QR scanning requires a camera on this device.';

  @override
  String get addressScanCameraRestricted =>
      'Screen Time or device management is blocking the camera on this device.';

  @override
  String get addressScanCloseScanner => 'Close scanner';

  @override
  String get addressScanDeniedTitle => 'You\'ve denied Camera access';

  @override
  String get addressScanGrantAccess => 'Grant access to your camera';

  @override
  String get addressScanTitle => 'Scan the address QR code';

  @override
  String get addressScanWrongNetwork =>
      'This QR code is for a different network.';

  @override
  String addressScanWrongNetworkNamed(String network) {
    return 'This QR code is for $network.';
  }

  @override
  String get addressScanZcashPrompt => 'Scan a Zcash QR code to continue';

  @override
  String get appBackDonation => 'Donation';

  @override
  String get appBackHardwareWallets => 'Hardware wallets';

  @override
  String get appBackImportMethods => 'Import methods';

  @override
  String get appBackReceive => 'Receive';

  @override
  String get appBackReview => 'Review';

  @override
  String get appBackSend => 'Send';

  @override
  String get appBackStatus => 'Status';

  @override
  String get appBackSubmitted => 'Submitted';

  @override
  String get appBackTransaction => 'Transaction';

  @override
  String get appExitBackHint => 'Go back again to exit';

  @override
  String appLinuxUpdateAvailable(String version) {
    return 'Vizor $version is available.';
  }

  @override
  String appLinuxUpdateAvailableTor(String version) {
    return 'Vizor $version is available. Your browser won’t use Vizor’s Tor connection.';
  }

  @override
  String get appLinuxUpdateOpenInBrowser => 'Open in browser';

  @override
  String get appOpenFailedTitle => 'Unable to open Vizor';

  @override
  String get appPrivacyPolicyTitle => 'Privacy Policy';

  @override
  String get appTermsOfUseTitle => 'Terms of Use';

  @override
  String get appUpdateApplyingMessage => 'Applying after Vizor closes.';

  @override
  String get appUpdateAvailableMessage => 'Download now or keep working.';

  @override
  String get appUpdateAvailableTitle => 'Update available';

  @override
  String appUpdateAvailableVersionTitle(String version) {
    return 'Update $version available';
  }

  @override
  String get appUpdateDismiss => 'Dismiss';

  @override
  String get appUpdateDownloading => 'Downloading';

  @override
  String appUpdateDownloadingMessage(int percent) {
    return '$percent% downloaded.';
  }

  @override
  String get appUpdateDownloadingTitle => 'Downloading update';

  @override
  String get appUpdateLater => 'Later';

  @override
  String get appUpdateNotes => 'What’s new';

  @override
  String get appUpdateNotesTitle => 'Release notes';

  @override
  String appUpdateNotesVersion(String version) {
    return 'Vizor v$version';
  }

  @override
  String get appUpdateReadyMessage => 'Restart when you are ready.';

  @override
  String get appUpdateReadyTitle => 'Update ready';

  @override
  String get appUpdateRestarting => 'Restarting';

  @override
  String get appUpdateRestartingTitle => 'Restarting Vizor';

  @override
  String biometricChangedMessage(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Face ID changed. Enter your passcode.',
      'touchId': 'Touch ID changed. Enter your passcode.',
      'fingerprint': 'Fingerprint changed. Enter your passcode.',
      'other': 'Biometric unlock changed. Enter your passcode.',
    });
    return '$_temp0';
  }

  @override
  String biometricEnableLabel(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Enable Face ID',
      'touchId': 'Enable Touch ID',
      'fingerprint': 'Enable fingerprint',
      'other': 'Enable biometrics',
    });
    return '$_temp0';
  }

  @override
  String biometricNameInline(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Face ID',
      'touchId': 'Touch ID',
      'fingerprint': 'fingerprint',
      'other': 'biometrics',
    });
    return '$_temp0';
  }

  @override
  String biometricNameOnboardingTitle(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Face ID',
      'touchId': 'Touch ID',
      'fingerprint': 'your fingerprint',
      'other': 'biometrics',
    });
    return '$_temp0';
  }

  @override
  String biometricNameStandalone(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Face ID',
      'touchId': 'Touch ID',
      'fingerprint': 'Fingerprint',
      'other': 'Biometrics',
    });
    return '$_temp0';
  }

  @override
  String biometricSignInLabel(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Sign in with Face ID',
      'touchId': 'Sign in with Touch ID',
      'fingerprint': 'Sign in with fingerprint',
      'other': 'Sign in with biometrics',
    });
    return '$_temp0';
  }

  @override
  String biometricUnlockFeatureInline(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Face ID unlock',
      'touchId': 'Touch ID unlock',
      'fingerprint': 'fingerprint unlock',
      'other': 'biometric unlock',
    });
    return '$_temp0';
  }

  @override
  String biometricUnlockFeatureLabel(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Face ID unlock',
      'touchId': 'Touch ID unlock',
      'fingerprint': 'Fingerprint unlock',
      'other': 'Biometric unlock',
    });
    return '$_temp0';
  }

  @override
  String biometricUseNextTimeLabel(String kind) {
    String _temp0 = intl.Intl.selectLogic(kind, {
      'face': 'Use Face ID next time',
      'touchId': 'Use Touch ID next time',
      'fingerprint': 'Use fingerprint next time',
      'other': 'Use biometrics next time',
    });
    return '$_temp0';
  }

  @override
  String get bip39PassphraseTitle => 'BIP39 Passphrase';

  @override
  String bip39PassphraseValue(String passphrase) {
    return 'BIP39 Passphrase: $passphrase';
  }

  @override
  String broadcastNoticeBroadcastFailed(
    String sent,
    String total,
    String txids,
    String detail,
  ) {
    return 'Broadcast failed after $sent/$total txs sent ($txids). Error: $detail';
  }

  @override
  String broadcastNoticeBroadcastStorageFailed(String txid, String detail) {
    return 'Broadcast succeeded (txid=$txid) but local storage failed. $detail. The transaction is on the network; check an explorer to confirm, and do not attempt to send again until the next sync reconciles your balance.';
  }

  @override
  String broadcastNoticeDatabaseUnavailable(String detail) {
    return 'Failed to open DB for broadcast after local transaction creation: $detail';
  }

  @override
  String broadcastNoticeExpired(
    String txid,
    String expiryHeight,
    String chainHeight,
  ) {
    return 'Hardware signing request expired before broadcast: txid=$txid, expiry height $expiryHeight, current chain height $chainHeight. Start the signing flow again so Vizor can build a fresh transaction.';
  }

  @override
  String broadcastNoticeRawTransactionUnavailable(String txid, String detail) {
    return 'Failed to get raw tx for $txid after local transaction creation: $detail';
  }

  @override
  String broadcastNoticeResponseUnavailable(String txid, String detail) {
    return 'Broadcast response was unavailable for txid=$txid ($detail). The transaction may already be on the network. Do not send again until sync or an explorer confirms whether this transaction was accepted.';
  }

  @override
  String broadcastNoticeRetentionFailed(String detail) {
    return 'Proposal input-lock retention also failed: $detail.';
  }

  @override
  String get broadcastNoticeRetryingLocally =>
      'It was stored locally and will retry automatically during sync until it is confirmed or expires.';

  @override
  String broadcastNoticeRouteUnavailable(
    String index,
    String total,
    String detail,
  ) {
    return 'Failed to open the broadcast route for transaction $index of $total; it was not stored: $detail';
  }

  @override
  String broadcastNoticeStorageFailed(String detail) {
    return 'A transaction may already be on the network, but local storage failed: $detail. Do not send again until sync or an explorer confirms the result.';
  }

  @override
  String get broadcastNoticeStoredLocally =>
      'The accepted-or-ambiguous transaction prefix was stored locally for recovery.';

  @override
  String broadcastNoticeTrackingFailed(String detail) {
    return 'Local tracking also failed: $detail. Check an explorer before retrying this send.';
  }

  @override
  String broadcastNoticeTransactionRejected(
    String index,
    String total,
    String detail,
  ) {
    return 'Transaction $index of $total was rejected and was not stored: $detail';
  }

  @override
  String broadcastNoticeTransactionUnknown(
    String index,
    String total,
    String detail,
  ) {
    return 'Transaction $index of $total has an unknown broadcast result: $detail';
  }

  @override
  String get capsLockWarning => 'Caps Lock is on';

  @override
  String carouselPageSemantics(
    String name,
    int page,
    int count,
    String message,
  ) {
    return '$name $page of $count. $message';
  }

  @override
  String carouselShowPage(String name, int page, int count) {
    return 'Show $name $page of $count';
  }

  @override
  String get commonActionNeeded => 'Action needed';

  @override
  String get commonAddAMessage => 'Add a message';

  @override
  String get commonAddAccount => 'Add account';

  @override
  String get commonAddressCopied => 'Address copied';

  @override
  String commonAddressForChain(String chain) {
    return '$chain address';
  }

  @override
  String get commonAddressLabel => 'Address label';

  @override
  String get commonAmount => 'Amount';

  @override
  String commonAvailableInMinutes(String min, String max) {
    return 'Available in $min–$max min';
  }

  @override
  String get commonAvailableInUnderMinute => 'Available in under 1 min';

  @override
  String get commonBack => 'Back';

  @override
  String commonBackTo(String destination) {
    return 'Back to $destination';
  }

  @override
  String get commonBackToWallet => 'Back to wallet';

  @override
  String get commonBalanceHidden => 'Balance hidden';

  @override
  String get commonBalanceShown => 'Balance shown';

  @override
  String get commonCalculatingEllipsis => 'Calculating…';

  @override
  String get commonCalculatingTotal => 'Calculating total';

  @override
  String get commonCamera => 'Camera';

  @override
  String get commonCameraDeniedTitle => 'You\'ve denied camera access';

  @override
  String get commonCameraRequestAgainHint =>
      'Request again, or enable manually\nin the System settings.';

  @override
  String get commonCameraRestrictedBody =>
      'Screen Time or device management\nis blocking the camera.';

  @override
  String get commonCameraRestrictedTitle => 'Camera access is restricted';

  @override
  String get commonCameraUnavailable => 'Camera unavailable';

  @override
  String get commonCameraUnavailableNow =>
      'The camera is unavailable right now.';

  @override
  String get commonCancel => 'Cancel';

  @override
  String get commonCancelFailedRetry =>
      'Could not finish cancelling. Please try again.';

  @override
  String get commonCancelShielding => 'Cancel shielding';

  @override
  String get commonCancellationFailed =>
      'Could not finish cancellation. Try again.';

  @override
  String get commonCancelling => 'Cancelling…';

  @override
  String get commonCannotBeUndone => 'This cannot be undone.';

  @override
  String get commonCards => 'Cards';

  @override
  String get commonChainAndAddress => 'Chain & address';

  @override
  String get commonChangeContactPicture => 'Change contact picture';

  @override
  String get commonCheckAgain => 'Check again';

  @override
  String get commonChecking => 'Checking...';

  @override
  String get commonCheckingEllipsis => 'Checking…';

  @override
  String get commonCheckingStatus => 'Checking status';

  @override
  String get commonCheckingYourLedger => 'Checking your Ledger';

  @override
  String get commonClear => 'Clear';

  @override
  String get commonClearContactLabel => 'Clear contact label';

  @override
  String get commonClearText => 'Clear text';

  @override
  String get commonClose => 'Close';

  @override
  String get commonCloseMessage => 'Close message';

  @override
  String get commonCoinholderVoting => 'Coinholder voting';

  @override
  String get commonCompleted => 'Completed';

  @override
  String get commonConfirmOpeningZcash => 'Confirm opening Zcash';

  @override
  String get commonConfirmWithKeystone => 'Confirm with Keystone';

  @override
  String get commonConfirming => 'Confirming';

  @override
  String get commonConnectLedger => 'Connect Ledger';

  @override
  String get commonConnecting => 'Connecting…';

  @override
  String get commonContactLabelHint => 'Add label 1-20 characters';

  @override
  String get commonContacts => 'Contacts';

  @override
  String get commonContinue => 'Continue';

  @override
  String get commonContinueAnyway => 'Continue anyway';

  @override
  String get commonContinueToReview => 'Continue to review';

  @override
  String get commonCopied => 'Copied';

  @override
  String get commonCopy => 'Copy';

  @override
  String get commonCopyAddress => 'Copy address';

  @override
  String get commonCopyLink => 'Copy link';

  @override
  String get commonCopyShieldedAddress => 'Copy shielded address';

  @override
  String get commonCouldnTCloseTheCardTry =>
      'Couldn’t close the card. Try again.';

  @override
  String get commonCreated => 'Created';

  @override
  String get commonCreating => 'Creating…';

  @override
  String get commonCustomiseAccount => 'Customise Account';

  @override
  String get commonCustomiseWallet => 'Customise wallet';

  @override
  String get commonDefault => 'Default';

  @override
  String get commonDefaultCamera => 'Default camera';

  @override
  String commonDetails(String details) {
    return 'Details: $details';
  }

  @override
  String get commonDismissNotification => 'Dismiss notification';

  @override
  String get commonDone => 'Done';

  @override
  String get commonDownload => 'Download';

  @override
  String get commonDurationOneHour => '1hr';

  @override
  String get commonDurationOneMinute => '1min';

  @override
  String get commonEdit => 'Edit';

  @override
  String get commonEnableWindowsCameraAccess => 'Enable Windows camera access';

  @override
  String get commonEnterAmount => 'Enter amount';

  @override
  String commonEnterAmountIn(String currency) {
    return 'Enter amount in $currency';
  }

  @override
  String get commonEnterAmountInUsd => 'Enter amount in USD';

  @override
  String get commonErrorDetailsHint =>
      'This is the original error text. If the problem keeps happening, copy it and send it to support.';

  @override
  String get commonErrorDetailsTitle => 'Error details';

  @override
  String get commonFailed => 'Failed';

  @override
  String get commonFeatureInProgress => 'This feature is still in progress.';

  @override
  String get commonFullAddress => 'Full address';

  @override
  String get commonGetSignature => 'Get signature';

  @override
  String get commonGoBack => 'Go back';

  @override
  String get commonGoHome => 'Go home';

  @override
  String get commonGuaranteedMinimum => 'Guaranteed minimum';

  @override
  String get commonImporting => 'Importing...';

  @override
  String get commonInProgress => 'In progress';

  @override
  String get commonInformation => 'Information';

  @override
  String get commonJustNow => 'just now';

  @override
  String get commonKeepQrSteady => 'Keep the QR code steady and fully visible.';

  @override
  String get commonKeepScreenAwake => 'Keep screen awake';

  @override
  String get commonKeepVizorOpenWhileTheTransaction =>
      'Keep Vizor open while the transaction is sent.';

  @override
  String get commonKeystoneAfterScan =>
      'After you scanned, click Get signature.';

  @override
  String commonKeystoneScanPrompt(String icon) {
    return 'Tap $icon on your Keystone,\nthen scan this QR code';
  }

  @override
  String get commonKeystoneScanSignatureResult =>
      'Open the signature result QR on Keystone, then scan again.';

  @override
  String get commonKeystoneScanTransaction =>
      'Use your Keystone wallet to scan this transaction QR code. Follow the steps on your device.';

  @override
  String get commonKeystoneSignatureCouldNotBeApplied =>
      'Keystone signature could not be applied.';

  @override
  String get commonKeystoneSigningCouldNotBePrepared =>
      'Keystone signing could not be prepared.';

  @override
  String get commonKnight => 'Knight';

  @override
  String get commonLedgerNeedsAttention => 'Ledger needs attention';

  @override
  String get commonLedgerSigningCouldNotBeCompleted =>
      'Ledger signing could not be completed. Check your device and try again.';

  @override
  String get commonLedgerSigningFailed => 'Ledger signing failed';

  @override
  String get commonLoading => 'Loading';

  @override
  String get commonLoadingActivity => 'Loading activity';

  @override
  String get commonLoadingCamera => 'Loading camera...';

  @override
  String get commonLoadingDots => 'Loading...';

  @override
  String get commonLoadingQRCode => 'Loading QR code ...';

  @override
  String get commonMakeSureTheRoomIsWell =>
      'Make sure the room is well-lit and the QR code isn\'t reflecting glare.';

  @override
  String get commonManage => 'Manage';

  @override
  String get commonMemo => 'Memo';

  @override
  String get commonMessage => 'Message';

  @override
  String get commonMessageIsTooLong => 'Message is too long';

  @override
  String get commonMigrateToIronwood => 'Migrate to Ironwood';

  @override
  String get commonMigrating => 'Migrating...';

  @override
  String get commonMigrationStopped => 'Migration stopped';

  @override
  String get commonMigrationStoppedByNetworkUpgrade =>
      'Migration stopped by network upgrade';

  @override
  String get commonMoveTheQRCodeAFew =>
      'Move the QR code a few inches further from the camera so it can focus.';

  @override
  String get commonNetworkConversionFees => 'Network + conversion fees';

  @override
  String get commonNetworkFee => 'Network fee';

  @override
  String get commonNextStep => 'Next step';

  @override
  String get commonNoActiveAccount => 'No active account';

  @override
  String get commonNoActiveAccountSentence => 'No active account.';

  @override
  String get commonNoCameraCouldBeOpenedCheck =>
      'No camera could be opened. Check that a camera is connected and not in use by another app.';

  @override
  String get commonNoCameraFound => 'No camera found';

  @override
  String get commonNotAvailableYet => 'Not available yet';

  @override
  String get commonNotEnoughZec => 'Not enough ZEC';

  @override
  String get commonOk => 'OK';

  @override
  String get commonOnAMacYouCanUse =>
      'On a Mac, you can use Continuity Camera to scan with your iPhone instead.';

  @override
  String get commonOpenSettings => 'Open settings';

  @override
  String get commonOpenTheSignedTransactionQROn =>
      'Open the signed transaction QR on Keystone, then scan again.';

  @override
  String get commonPausedForNetworkUpgrade => 'Paused for network upgrade';

  @override
  String get commonPayInsufficientZec =>
      'You don\'t have enough ZEC for this payment. Try a smaller amount.';

  @override
  String get commonPayingButton => 'Paying';

  @override
  String get commonPaymentFailed => 'Payment failed';

  @override
  String get commonPaymentInProgress => 'Payment in progress';

  @override
  String get commonPaymentProgress => 'Payment progress';

  @override
  String get commonPaymentRefunded => 'Payment refunded';

  @override
  String get commonPaymentRequest => 'Payment request';

  @override
  String get commonPending => 'Pending';

  @override
  String get commonPleaseWait => 'Please wait';

  @override
  String get commonPrepareYourKeystoneWallet => 'Prepare your Keystone wallet';

  @override
  String get commonPreparing => 'Preparing';

  @override
  String get commonPreparingDots => 'Preparing...';

  @override
  String get commonPreparingEllipsis => 'Preparing…';

  @override
  String get commonPrivatelyFromShieldedBalance =>
      'Privately, from shielded balance';

  @override
  String get commonProvingParamsFailed =>
      'Required proving parameters could not be prepared.';

  @override
  String get commonQrNoAddress => 'QR code did not include an address.';

  @override
  String get commonQuit => 'Quit';

  @override
  String get commonRate => 'Rate';

  @override
  String get commonReadingSignature => 'Reading signature...';

  @override
  String get commonReadingSignatureEllipsis => 'Reading signature…';

  @override
  String get commonReceived => 'Received';

  @override
  String get commonRecipientGets => 'Recipient gets';

  @override
  String get commonRefundFee => 'Refund fee';

  @override
  String get commonRefundTo => 'Refund to';

  @override
  String commonRefundToAddress(String address) {
    return 'Refund to: $address';
  }

  @override
  String get commonRefunded => 'Refunded';

  @override
  String get commonRefundedAmount => 'Refunded amount';

  @override
  String get commonRemove => 'Remove';

  @override
  String get commonRequestAgain => 'Request again';

  @override
  String get commonResetVizor => 'Reset Vizor';

  @override
  String get commonResults => 'Results';

  @override
  String get commonResume => 'Resume';

  @override
  String get commonRetry => 'Retry';

  @override
  String get commonRetrySaving => 'Retry saving';

  @override
  String get commonReturnHome => 'Return home';

  @override
  String get commonReviewAndFinish => 'Review & finish';

  @override
  String get commonReviewPayment => 'Review Payment';

  @override
  String get commonReviewQuote => 'Review quote';

  @override
  String get commonReviewSwap => 'Review swap';

  @override
  String get commonSave => 'Save';

  @override
  String get commonSaveContact => 'Save contact';

  @override
  String get commonSaving => 'Saving';

  @override
  String get commonScanAgain => 'Scan again';

  @override
  String get commonScanOriginalQr => 'Scan original QR';

  @override
  String get commonScanQrCode => 'Scan QR Code';

  @override
  String get commonScanQrCodeSentenceCase => 'Scan QR code';

  @override
  String get commonScanToSign => 'Scan to sign';

  @override
  String get commonScanWithKeystone => 'Scan with Keystone';

  @override
  String get commonScanWithYourKeystone => 'Scan with your Keystone';

  @override
  String get commonSelectAccount => 'Select account';

  @override
  String get commonSelectContactPicture => 'Select contact picture';

  @override
  String get commonSelectRecipient => 'Select Recipient';

  @override
  String get commonSelectedContact => 'Selected contact';

  @override
  String get commonSendFailed => 'Send failed';

  @override
  String get commonSendZec => 'Send ZEC';

  @override
  String get commonSending => 'Sending...';

  @override
  String get commonSensitiveContentHidden => 'Sensitive content hidden';

  @override
  String get commonSentSuccessfully => 'Sent successfully';

  @override
  String get commonShieldedAddress => 'Shielded address';

  @override
  String get commonShieldedBalance => 'Shielded balance';

  @override
  String get commonShieldedSuccessfully => 'Shielded successfully';

  @override
  String get commonShielding => 'Shielding...';

  @override
  String get commonShowDetails => 'Show details';

  @override
  String get commonShowFullAddress => 'Show full address';

  @override
  String get commonShowTransactionQR => 'Show transaction QR';

  @override
  String get commonSigningCancelledBeforeParams =>
      'Signing was cancelled before proving parameters were downloaded.';

  @override
  String get commonSigningExpired =>
      'Transaction expired before it could be signed.';

  @override
  String get commonSlippageTolerance => 'Slippage tolerance';

  @override
  String get commonStepOneOfTwo => 'Step 1/2';

  @override
  String get commonStepTwoOfTwo => 'Step 2/2';

  @override
  String get commonSubmittingTransaction => 'Submitting transaction';

  @override
  String get commonSupportVizor => 'Support Vizor';

  @override
  String get commonSwapFailed => 'Swap failed';

  @override
  String get commonSwapFee => 'Swap fee';

  @override
  String get commonSwapProgress => 'Swap progress';

  @override
  String get commonSwapRefunded => 'Swap refunded';

  @override
  String commonSymbolRecipient(String symbol) {
    return '$symbol recipient';
  }

  @override
  String commonSymbolRefundAddress(String symbol) {
    return '$symbol refund address';
  }

  @override
  String get commonSyncing => 'Syncing';

  @override
  String get commonThisQRCodeCouldNotBe =>
      'This QR code could not be decoded as a Keystone signature.';

  @override
  String get commonThisQRCodeDoesNotMatch =>
      'This QR code does not match the current Keystone request.';

  @override
  String get commonTimeSUp => 'Time’s up';

  @override
  String get commonTimestamp => 'Timestamp';

  @override
  String get commonTo => 'To';

  @override
  String commonToAddressOnChain(String address, String chain) {
    return 'To: $address on $chain';
  }

  @override
  String get commonToggleFlashlight => 'Toggle flashlight';

  @override
  String get commonTotal => 'Total';

  @override
  String get commonTransactionExpired => 'Transaction expired';

  @override
  String get commonTransactionHashCopied => 'Transaction hash copied';

  @override
  String get commonTransparentAddress => 'Transparent address';

  @override
  String get commonTryAgain => 'Try again';

  @override
  String get commonTurnOnCameraAccessAndLet =>
      'Turn on Camera access and Let desktop apps access your camera in Windows Settings.';

  @override
  String get commonTxId => 'Tx ID';

  @override
  String get commonUnknown => 'Unknown';

  @override
  String get commonUnlockVizor => 'Unlock Vizor';

  @override
  String get commonUpdate => 'Update';

  @override
  String get commonUpdateFailed => 'Update failed';

  @override
  String get commonUpdating => 'Updating...';

  @override
  String get commonView => 'View';

  @override
  String get commonVizorIsCheckingWhetherTheZcash =>
      'Vizor is checking whether the Zcash app is ready.';

  @override
  String get commonVotingRound => 'Voting round';

  @override
  String get commonWaitingForConfirmation => 'Waiting for confirmation...';

  @override
  String get commonWaitingForWalletSync => 'Waiting for wallet sync';

  @override
  String get commonWelcomeBack => 'Welcome Back';

  @override
  String get commonWhatsThis => 'What\'s this?';

  @override
  String get commonWizard => 'Wizard';

  @override
  String get commonYouPay => 'You pay';

  @override
  String get commonYourePaying => 'You\'re paying';

  @override
  String get commonYoureReceiving => 'You\'re receiving';

  @override
  String get commonZcashAddress => 'Zcash address';

  @override
  String get donationDonatingTo => 'Donating to';

  @override
  String get donationEnterAmount => 'Enter your amount';

  @override
  String get donationPriceUnavailable => 'Price unavailable';

  @override
  String get donationReviewAmountTitle => 'Review Amount';

  @override
  String get donationSendingFrom => 'Sending from';

  @override
  String get donationSendingFromYour => 'Sending from your';

  @override
  String get donationSwitchCurrency => 'Switch between ZEC and USD';

  @override
  String get donationThanksTitle => 'Thank you for supporting Vizor';

  @override
  String get endpointAutomatic => 'Automatic';

  @override
  String get endpointAutomaticSelecting => 'Automatic · Selecting...';

  @override
  String endpointAutomaticWithHost(String endpoint) {
    return 'Automatic · $endpoint';
  }

  @override
  String endpointCurrent(String endpoint) {
    return 'Current: $endpoint';
  }

  @override
  String get endpointCustom => 'Custom endpoint';

  @override
  String get endpointErrorAutomaticUnavailable =>
      'Automatic selection is unavailable.';

  @override
  String get endpointErrorEmpty => 'Enter an endpoint.';

  @override
  String get endpointErrorHost => 'Enter a valid hostname and port.';

  @override
  String get endpointErrorHttps => 'Use an https:// endpoint.';

  @override
  String get endpointErrorNoSelection => 'Select an endpoint.';

  @override
  String get endpointErrorPort =>
      'Include a valid port, for example us.zec.stardust.rest:443.';

  @override
  String get endpointErrorSpaces => 'Endpoint cannot contain spaces.';

  @override
  String endpointErrorWrongNetwork(
    String endpointNetwork,
    String walletNetwork,
  ) {
    return 'Endpoint is for $endpointNetwork, but this wallet uses $walletNetwork.';
  }

  @override
  String get endpointFailoverSwitchedBack =>
      'Selected endpoint recovered. Switched back.';

  @override
  String get endpointFailoverSwitchedToFallback =>
      'Selected endpoint is unstable. Switched to fallback endpoint.';

  @override
  String get endpointLatencyUnavailable => 'Unavailable';

  @override
  String get endpointLatencyWrongNetwork => 'Wrong network';

  @override
  String endpointRegionName(String region) {
    String _temp0 = intl.Intl.selectLogic(region, {
      'standard': 'Default',
      'europe': 'Europe',
      'global': 'Global',
      'americas': 'Americas',
      'asiaPacific': 'Asia Pacific',
      'community': 'Community',
      'testnet': 'Testnet',
      'regtest': 'Regtest',
      'other': 'Other',
    });
    return '$_temp0';
  }

  @override
  String get endpointSaveFailed => 'Couldn\'t save the endpoint. Try again.';

  @override
  String get endpointSelecting => 'Selecting an endpoint…';

  @override
  String get endpointUpdate => 'Update endpoint';

  @override
  String get endpointUpdated => 'Endpoint updated';

  @override
  String get endpointUseAutomatic => 'Use automatic selection';

  @override
  String get enhancePirChanging => 'Changing setting…';

  @override
  String get enhancePirOptOutPending =>
      'Private queries are still on. Try turning them off again.';

  @override
  String get enhancePirRaisePending =>
      'Private queries are on. Private transparent recovery could not start yet and will be retried.';

  @override
  String get enhancePirUnchanged => 'Setting unchanged. Try again.';

  @override
  String get fileTypeCsv => 'CSV file';

  @override
  String get fileTypePng => 'PNG image';

  @override
  String get homeActivityEmpty => 'No activity, yet...';

  @override
  String get homeActivityEmptyHint => 'How about running your first ZEC tx?';

  @override
  String get homeActivityEmptyHintMobile =>
      'How about running your\nfirst ZEC tx?';

  @override
  String get homeActivityUnavailable => 'Unable to load activity.';

  @override
  String get homeBackupSubtitle => 'Back up your secret passphrase\nLast step';

  @override
  String get homeBackupTitle => 'Secure your wallet';

  @override
  String get homeDismiss => 'Dismiss';

  @override
  String get homeEducationSubtitle =>
      'Privacy, address types, and what to expect';

  @override
  String get homeEducationTitle => 'Learn about Zcash';

  @override
  String get homeFindingFundsTitle => 'We\'re finding\nyour funds...';

  @override
  String get homeImportingBodyMobile =>
      'Hang tight ... It might take some time. Keep Vizor open & running.';

  @override
  String get homeImportingDetail =>
      'It might take some time.\nKeep Vizor open & running.';

  @override
  String homeImportingDetailNamed(String name) {
    return 'Importing $name\nKeep Vizor open & running.';
  }

  @override
  String get homeImportingTitle => 'We\'re importing\nyour wallet...';

  @override
  String get homeImportingTitleMobile => 'We\'re importing your wallet...';

  @override
  String get homeKeepAwakeBody =>
      'Your phone pauses syncing when screen is off. This allows sync to finish faster.';

  @override
  String get homeKeepAwakeLater => 'Maybe later';

  @override
  String get homeKeepAwakeLockNote =>
      'The app locks after 1 minute of inactivity. Syncing continues behind the lock.';

  @override
  String get homeKeepAwakeSettingsNote =>
      'You can change this anytime in the Settings.';

  @override
  String get homeKeepAwakeTitle => 'Stay awake to sync?';

  @override
  String get homeKeystoneAddressReady => 'Your Post-quantum address is ready.';

  @override
  String get homeKeystoneAddressSetup => 'Set up Post-quantum address';

  @override
  String get homeLedgerApprovalNotAccepted =>
      'Your Ledger couldn’t accept this approval. Earlier approvals were already sent.';

  @override
  String get homeLedgerBroadcastNotStored =>
      'The shield transaction reached the network but was not stored locally. Do not try again until sync confirms it.';

  @override
  String get homeLedgerBroadcastUnknown =>
      'The shield transaction may have reached the network. Check activity before trying again.';

  @override
  String get homeLedgerContextChanged =>
      'The selected account or network changed. Return to your wallet.';

  @override
  String get homeLedgerInputsRemaining => 'Inputs remaining';

  @override
  String get homeLedgerNoFundsRemain =>
      'No spendable transparent funds remain. Return to your wallet.';

  @override
  String get homeLedgerNoSapling =>
      'This Ledger preview does not support Sapling inputs or outputs.';

  @override
  String get homeLedgerPausedBelowThreshold =>
      'The remaining funds are below the shielding threshold.';

  @override
  String get homeLedgerPausedTitle => 'Shielding paused';

  @override
  String get homeLedgerPausedWalletChanges =>
      'Shielding paused while wallet changes finish. Return to your wallet.';

  @override
  String get homeLedgerRejected =>
      'The shield transaction was rejected on your Ledger.';

  @override
  String get homeLedgerRoundFeeNotice =>
      'Each approval creates a separate transaction with its own network fee.';

  @override
  String homeLedgerRoundSentBelowThreshold(int round) {
    return 'Round $round was sent. The remaining funds are below the shielding threshold.';
  }

  @override
  String homeLedgerRoundSentNoReduction(int round) {
    return 'Round $round was sent, but no reduction in spendable inputs could be confirmed. Wait for sync before shielding again.';
  }

  @override
  String homeLedgerRoundSentUnchecked(int round) {
    return 'Round $round was sent, but the remaining funds could not be checked. Return to your wallet and try again after sync.';
  }

  @override
  String get homeLedgerShieldTitle => 'Shield with Ledger';

  @override
  String get homeLedgerShieldingFailed =>
      'Ledger shielding could not be completed.';

  @override
  String homeLoadFailed(String details) {
    return 'Something went wrong. Try again in a moment.\n\nDetails: $details';
  }

  @override
  String get homeMigrationRequired => 'Migration required';

  @override
  String get homeMigrationRequiredTitle => 'Migration Required';

  @override
  String homeMigrationStillMigrating(String amount) {
    return '$amount still migrating';
  }

  @override
  String get homeNu9HardwareBody =>
      'Fewer notes could save time during the NU9 key switch.';

  @override
  String get homeNu9Hide => 'Hide suggestion';

  @override
  String get homeNu9Review => 'Review plan';

  @override
  String get homeNu9Title => 'Consolidate notes';

  @override
  String get homePasswordChangeUnverified =>
      'We couldn\'t verify the previous password change. Try again or restart Vizor.';

  @override
  String get homePayInUsdc => 'Pay in USDC';

  @override
  String get homeReceive => 'Receive';

  @override
  String get homeReceiveFirstZec => 'Receive your first ZEC';

  @override
  String get homeReceiveReceiveSubtitle => 'Share your address or QR code';

  @override
  String get homeReceiveRedeemGiftCard => 'Redeem gift card';

  @override
  String get homeReceiveRedeemGiftCardSubtitle => 'Add a card someone sent you';

  @override
  String get homeRecentActivity => 'Recent activity';

  @override
  String get homeSeeAll => 'See all';

  @override
  String get homeSend => 'Send';

  @override
  String get homeSetupBackupCaption => 'You need it to restore this wallet';

  @override
  String get homeSetupBackupMessage =>
      'Back up your wallet. Keep your secret passphrase safe.';

  @override
  String get homeSetupBackupTitle => 'Back up your secret passphrase';

  @override
  String get homeSetupCarouselLabel => 'Wallet setup';

  @override
  String get homeSetupCarouselName => 'wallet setup banner';

  @override
  String get homeSetupEducationCaption => 'How it keeps your payments private';

  @override
  String get homeSetupEducationMessage =>
      'Learn how Zcash protects your privacy and which address to use.';

  @override
  String get homeSetupEducationTitle => 'Get to know Zcash';

  @override
  String get homeShield => 'Shield';

  @override
  String get homeShieldAfterScan => 'After you scanned, click Get Signature.';

  @override
  String get homeShieldApproveTitle => 'Approve with Keystone';

  @override
  String get homeShieldAttentionTitle => 'Shielding needs attention';

  @override
  String get homeShieldBackToWalletTitleCase => 'Back to Wallet';

  @override
  String get homeShieldBalanceTitle => 'Transparent Balance';

  @override
  String get homeShieldBroadcastNotStored =>
      'The shield transaction reached the network, but Vizor could not store it locally. Do not try again until sync or an explorer confirms the latest status.';

  @override
  String get homeShieldBroadcastUnknown =>
      'The shield transaction may have reached the network, but confirmation timed out. Check activity before trying again.';

  @override
  String get homeShieldBroadcastingTitle => 'Broadcasting shield tx';

  @override
  String get homeShieldCameraDenied =>
      'Allow camera access in Settings to scan Keystone signatures.';

  @override
  String get homeShieldCancelled => 'Shielding was cancelled.';

  @override
  String get homeShieldCancelledBeforeParams =>
      'Shielding was cancelled before proving parameters were downloaded.';

  @override
  String get homeShieldComplete => 'Complete';

  @override
  String get homeShieldDrag => 'Drag to shield';

  @override
  String get homeShieldErrorBroadcast =>
      'Shield transaction could not be broadcast.';

  @override
  String get homeShieldErrorBroadcastFailed =>
      'Couldn\'t broadcast your shielding transaction. Try again.';

  @override
  String get homeShieldErrorCouldNotShield =>
      'Couldn\'t shield your balance. Try again.';

  @override
  String get homeShieldErrorGeneric =>
      'Shield balance failed. Please try again.';

  @override
  String get homeShieldErrorHardware =>
      'This hardware wallet can\'t shield funds yet.';

  @override
  String get homeShieldErrorNotFinalized =>
      'Shield transaction could not be finalized.';

  @override
  String get homeShieldErrorSeedUnavailable =>
      'Secret Passphrase isn\'t available for this account.';

  @override
  String get homeShieldErrorSyncFirst =>
      'Sync the wallet before shielding transparent balance.';

  @override
  String get homeShieldErrorTooSmall =>
      'Transparent balance is too small to shield after fees.';

  @override
  String get homeShieldErrorWaitForSync =>
      'Wait for sync to finish, then shield.';

  @override
  String get homeShieldFailedTitle => 'Shielding could not be completed';

  @override
  String get homeShieldGetSignature => 'Get Signature';

  @override
  String get homeShieldKeystoneQrSemantics => 'Keystone transaction QR';

  @override
  String get homeShieldNow => 'Shield now';

  @override
  String get homeShieldQueuedForRetry =>
      'Shielding queued for retry. Check Activity.';

  @override
  String get homeShieldQueuedTitle => 'Shielding queued';

  @override
  String get homeShieldReject => 'Reject';

  @override
  String get homeShieldScanTitle => 'Scan your Keystone signature';

  @override
  String get homeShieldScanToSign => 'Scan the QR code to sign';

  @override
  String get homeShieldScanWrongQr =>
      'Open the signed shield QR on Keystone, then scan again.';

  @override
  String homeShieldScanning(int progress) {
    return 'Scanning… $progress%';
  }

  @override
  String get homeShieldShowQr => 'Show QR';

  @override
  String get homeShieldSignTitle => 'Sign tx on your Keystone';

  @override
  String get homeShieldStatusUncertain =>
      'The shield transaction status is uncertain. Check activity before trying again.';

  @override
  String get homeShieldWaitingForPrivateRecovery =>
      'Vizor is catching up with the latest block. Try again in a moment; your Keystone signature is kept.';

  @override
  String get homeShieldingBalance => 'Shielding your balance…';

  @override
  String homeTransparentBalance(String balance) {
    return 'Transparent: $balance';
  }

  @override
  String get homeTransparentCatchingUp =>
      'Shield is unavailable while Vizor checks that these funds are still unspent.';

  @override
  String homeTransparentLastKnown(String amount) {
    return '$amount (last known)';
  }

  @override
  String homeTransparentLastKnownStopped(String amount) {
    return '$amount (last known, recovery stopped)';
  }

  @override
  String get homeTransparentRecoveryStopped => 'Recovery stopped';

  @override
  String get homeTransparentStopIncompatibleServer =>
      'This private query server couldn\'t be used. Choose another in Settings or update Vizor.';

  @override
  String get homeTransparentStopLegacyDiscrepancy =>
      'Earlier public records don\'t match private recovery. Turning off Private queries discards privately recovered records and looks up transparent funds publicly.';

  @override
  String get homeTransparentStopOptOutUnfinished =>
      'Turning off Private queries didn\'t finish. Turn it off again in Settings to look up transparent funds publicly.';

  @override
  String get homeTransparentStopQuarantined =>
      'Private recovery found conflicting records for this account. Turning off Private queries discards privately recovered records and looks up transparent funds publicly.';

  @override
  String get homeTransparentStopStalled =>
      'Private recovery can\'t make progress for this account. Vizor will try again later.';

  @override
  String get homeTransparentStopWithdrawn =>
      'The private recovery service withdrew data for this account. Vizor will try again later.';

  @override
  String get homeTransparentUnavailable => 'Unavailable';

  @override
  String get homeVotingSemantics => 'Open coinholder voting';

  @override
  String get homeVotingSubtitle => 'Help to shape the network';

  @override
  String get hybridEncryption => 'Post-quantum encryption';

  @override
  String get hybridEncryptionTooltip =>
      'This payment combines traditional and post-quantum encryption to help keep its contents private, even against future quantum computers.';

  @override
  String get incomingLinkGiftBusy =>
      'Finish or cancel your current task to open this gift card.';

  @override
  String get incomingLinkGiftSetup =>
      'Finish account setup to open this gift card.';

  @override
  String get incomingLinkHomeBusy =>
      'Finish or cancel your task, then reopen the link.';

  @override
  String get incomingLinkHomeSetup =>
      'Finish account setup, then reopen the link.';

  @override
  String get incomingLinkPaymentBusy =>
      'Finish or cancel your current task to open this payment request.';

  @override
  String keySwitchBody(String amount, String from) {
    return 'Your $amount in $from is still held by your old keys. Your new quantum-safe keys come from the same secret passphrase, so there\'s nothing new to back up. You\'ll review the migration plan before any funds move.';
  }

  @override
  String get keySwitchConfirming => 'Confirming your upgrade';

  @override
  String get keySwitchDone => 'Migrated to new keys';

  @override
  String get keySwitchFrom => 'old keys';

  @override
  String keySwitchHomeFirst(String pool, String total) {
    return '$pool: upgrade 1 of $total';
  }

  @override
  String keySwitchHomeProgress(String done, String pool, String total) {
    return '$pool: $done of $total upgraded';
  }

  @override
  String get keySwitchIronwoodSwitchedTagline =>
      'You already use new keys for other funds.';

  @override
  String get keySwitchIronwoodTagline =>
      'Do it now, or with your next payment.';

  @override
  String get keySwitchNewKeys => 'New keys';

  @override
  String get keySwitchOldKeys => 'Old keys';

  @override
  String get keySwitchPending => 'Migrating to new keys';

  @override
  String get keySwitchPublicRecoveryBody =>
      'Vizor can switch to public queries for this transaction. The server can see which block ranges you request. Cancel to retry privately later.';

  @override
  String get keySwitchPublicRecoveryConfirm => 'Use public queries';

  @override
  String get keySwitchPublicRecoveryTitle =>
      'Private Ironwood recovery is unavailable';

  @override
  String get keySwitchScanKeys => 'Scan Keystone to see full balance';

  @override
  String get keySwitchScanKeysHint =>
      'On your Keystone, tap •••, then Connect software wallet and Vizor.';

  @override
  String get keySwitchScanKeysMismatch =>
      'This code has no new keys for this account. Use this account\'s Keystone with its latest firmware.';

  @override
  String keySwitchStepTagline(String amount, String step, String total) {
    return 'Upgrade $step of $total moves $amount now.';
  }

  @override
  String keySwitchSubmittedBody(String amount) {
    return '$amount is on its way to your new keys.';
  }

  @override
  String get keySwitchTitle => 'Upgrade your old funds';

  @override
  String keySwitchUpgradeIronwood(String amount) {
    return 'Upgrade $amount in Ironwood';
  }

  @override
  String get keyringLockedBody =>
      'Vizor cannot access your system keyring. Unlock the keyring, then choose Retry. A system prompt may ask for your keyring password.';

  @override
  String get keyringNoResponse => 'The keyring did not respond. Try again.';

  @override
  String get keyringOpeningTitle => 'Opening Vizor';

  @override
  String get keyringPromptBody =>
      'Complete any system keyring prompt to continue in Vizor.';

  @override
  String get keyringRestartHint => 'Quit and restart Vizor to try again.';

  @override
  String get keyringSaveUnconfirmedBody =>
      'Vizor could not confirm whether your changes were saved. Quit and restart Vizor before continuing.';

  @override
  String get keyringSaveUnconfirmedTitle => 'Unable to confirm the save';

  @override
  String get keyringTryingTitle => 'Trying secure storage';

  @override
  String get keyringUnavailableBody =>
      'Vizor cannot connect to the system keyring. Try again, or quit and restart Vizor.';

  @override
  String get keyringUnavailableTitle => 'Secure storage is unavailable';

  @override
  String get keyringUnlockTitle => 'Unlock your keyring';

  @override
  String get keyringUnreadableBody =>
      'Vizor could not read the data in your system keyring. Retry after restoring access, or quit Vizor.';

  @override
  String get keyringUnreadableTitle => 'Unable to read secure storage';

  @override
  String keystoneAccountsFound(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count accounts found',
      one: '1 account found',
    );
    return '$_temp0';
  }

  @override
  String get keystoneAllowCamera => 'Allow camera';

  @override
  String get keystoneBatchCannotSignDeposit =>
      'This deposit uses inputs that Keystone batch signing cannot sign.';

  @override
  String get keystoneBatchCannotSignTx =>
      'This transaction uses inputs that Keystone batch signing cannot sign.';

  @override
  String get keystoneBatchTooManyInputsDeposit =>
      'This deposit uses too many inputs for Keystone batch signing. Try a smaller amount.';

  @override
  String get keystoneBatchTooManyInputsTx =>
      'This transaction uses too many inputs for Keystone batch signing. Try a smaller amount.';

  @override
  String get keystoneBirthdayInvalidHeight =>
      'That doesn\'t look like a valid block height.';

  @override
  String get keystoneBirthdaySubtitle =>
      'It helps us import your wallet faster.';

  @override
  String get keystoneBonsaiAddressBody =>
      'Share your Keystone public key to see your vault address.';

  @override
  String get keystoneBonsaiAddressTitle => 'Set up your address';

  @override
  String get keystoneBonsaiKeysBody =>
      'Scan this QR with your Keystone. Then scan the keys it shows.';

  @override
  String get keystoneBonsaiKeysFailed =>
      'Keystone\'s keys couldn\'t be saved. Scan the QR again.';

  @override
  String get keystoneBonsaiKeysScan => 'Scan keys';

  @override
  String get keystoneBonsaiKeysTitle => 'Share Post-quantum keys';

  @override
  String get keystoneBonsaiOpenCamera => 'Open camera';

  @override
  String get keystoneBonsaiRequestTitle => 'Share a public key';

  @override
  String get keystoneBonsaiScanRequest =>
      'Point your Keystone camera at this QR code.';

  @override
  String get keystoneBonsaiScanResponse =>
      'Open this computer’s camera and scan the QR code on your Keystone.';

  @override
  String get keystoneBonsaiScanWithVizor => 'Scan with Vizor';

  @override
  String get keystoneBonsaiShare => 'Share public key';

  @override
  String get keystoneCameraDeniedTitle => 'You\'ve denied the Camera access';

  @override
  String get keystoneCameraEnableBody =>
      'A camera is required to connect Keystone.\nYou can revert this in settings anytime later.';

  @override
  String get keystoneCameraEnableTitle => 'Enable camera access';

  @override
  String get keystoneCameraExternal => 'External';

  @override
  String get keystoneCameraFront => 'Front';

  @override
  String get keystoneCameraGiftBody =>
      'A camera is required to scan the gift card QR code.\nYou can revert this in settings anytime later.';

  @override
  String keystoneCameraNameDefault(String name) {
    return '$name (Default)';
  }

  @override
  String get keystoneCameraNormal => 'Normal';

  @override
  String get keystoneCameraOffAllow =>
      'Camera access is off. Allow it in Settings to scan Keystone signatures.';

  @override
  String get keystoneCameraUnavailableBody =>
      'Keystone import uses camera QR scanning only.\nConnect a camera and try again.';

  @override
  String get keystoneCameraWide => 'Wide';

  @override
  String get keystoneCameraZoom => 'Zoom';

  @override
  String get keystoneConfirmSelection => 'Confirm selection';

  @override
  String get keystoneEnlargeQr => 'Enlarge QR';

  @override
  String get keystoneFirmwareBody =>
      'Make sure your Keystone is on the latest Cypherpunk firmware. ';

  @override
  String get keystoneFirmwareDownloadSemantics => 'Download Keystone firmware';

  @override
  String get keystoneFirmwareLinkLabel => 'link';

  @override
  String get keystoneFirmwareOpenPage => 'Open Keystone firmware page';

  @override
  String get keystoneFirmwareTitle => 'Check Keystone firmware';

  @override
  String keystoneFirmwareUpdate(String link) {
    return 'Update to the latest Keystone firmware at $link';
  }

  @override
  String get keystoneImReadyNow => 'I\'m ready now';

  @override
  String get keystoneNewKeysNeeded =>
      'Vizor needs the new keys from your Keystone. Scan it from Home first.';

  @override
  String get keystoneOnVizor => 'On Vizor';

  @override
  String get keystoneOnYourKeystone => 'On your Keystone';

  @override
  String get keystonePrepareToConnectTitle => 'Prepare to connect';

  @override
  String get keystonePreparingQr => 'Preparing QR';

  @override
  String get keystoneReadingQr => 'Reading QR...';

  @override
  String get keystoneScanCameraRequired =>
      'Keystone import uses camera QR scanning only. Connect a camera and try again.';

  @override
  String get keystoneScanCaption => 'Scan the Keystone account QR';

  @override
  String get keystoneScanCaptionConfirm =>
      'Scan the QR code on your Keystone to confirm';

  @override
  String get keystoneScanDecodeFailed =>
      'This QR code could not be decoded as a Keystone Zcash account.';

  @override
  String get keystoneScanHelpClose => 'Close scan help';

  @override
  String get keystoneScanIssuesTitle => 'Scanning issues?';

  @override
  String get keystoneScanNoAccounts =>
      'No Zcash accounts were found on this Keystone QR.';

  @override
  String get keystoneScanOpenAccountQr =>
      'Open the Zcash account QR on Keystone, then scan again.';

  @override
  String keystoneScanProgress(int progress) {
    return 'Scanning... $progress%';
  }

  @override
  String get keystoneScanReadingAccounts => 'Reading accounts...';

  @override
  String get keystoneSelectCamera => 'Select Camera';

  @override
  String get keystoneStepHowToConnect => 'How to Connect';

  @override
  String get keystoneStepOpenSoftwareWallet =>
      'Tap ••• (top right), then Connect software wallet.';

  @override
  String get keystoneStepScanDynamicQr =>
      'Scan the dynamic QR code on your Keystone.';

  @override
  String get keystoneStepSelectAccount => 'Select Account';

  @override
  String get keystoneStepSelectVizor => 'Select Vizor (or ZODL)';

  @override
  String get keystoneSubmittingTransaction => 'Submitting the transaction';

  @override
  String get keystoneTipGiftFullScreen =>
      'Open the gift card QR code full screen on another device.';

  @override
  String get keystoneTipMoveKeystoneFurther =>
      'Move your Keystone a few inches further from the camera so it can focus.';

  @override
  String get keystoneTipTapFullScreen =>
      'Tap the QR code on your Keystone to show it full screen. This is the easiest fix.';

  @override
  String get keystoneTroubleScanning => 'Trouble scanning?';

  @override
  String get keystoneTryAgainWithKeystone => 'Try again with Keystone';

  @override
  String get ledgerAccountIndexFieldLabel => 'Ledger account index (0–100)';

  @override
  String get ledgerAccountIndexHint =>
      'Keep 0 unless you used a different index for this Ledger account.';

  @override
  String get ledgerAccountIndexLabel => 'Account index (0–100)';

  @override
  String get ledgerAccountIndexOutOfRange =>
      'Account index must be between 0 and 100.';

  @override
  String get ledgerAddAccountNote =>
      'View your balance and activity in Vizor. Transactions still need approval on Ledger.';

  @override
  String get ledgerAddAccountTitle => 'Add Ledger account';

  @override
  String get ledgerAdvancedOptions => 'Advanced options';

  @override
  String ledgerAppSemanticsLabel(String appName) {
    return '$appName app';
  }

  @override
  String get ledgerAppUpdateRequiredTitle => 'Ledger app update required';

  @override
  String get ledgerApproveShareAccountKeys =>
      'Approve sharing your viewing key and Bonsai public key with Vizor.';

  @override
  String ledgerApproveShareAccountKeysForAccount(String number) {
    return 'Approve sharing the viewing key and Bonsai public key for Account #$number.';
  }

  @override
  String get ledgerApproveShareViewingKey =>
      'Approve sharing your viewing key with Vizor.';

  @override
  String ledgerApproveShareViewingKeyForAccount(String number) {
    return 'Approve sharing the viewing key for Account #$number.';
  }

  @override
  String get ledgerBalanceActivityNote =>
      'See your balance and activity in Vizor.\nApprove transactions on Ledger.';

  @override
  String get ledgerBleDeclinedOpen =>
      'Opening Zcash was declined on Ledger. Try again when you’re ready.';

  @override
  String get ledgerBleDeclinedShare =>
      'Sharing was declined on Ledger. Try again when you’re ready.';

  @override
  String get ledgerBleReadFailedTryAgain =>
      'Vizor could not read this Ledger account. Try again.';

  @override
  String get ledgerBleReadFailedUsb =>
      'Vizor could not read this Ledger account. Reconnect Ledger with a USB cable, unlock it with your PIN, and open the Zcash app. Then try again.';

  @override
  String get ledgerBluetoothConnection => 'Bluetooth connection';

  @override
  String get ledgerBluetoothModelsList => 'Nano X, Flex, Stax, and Nano Gen5';

  @override
  String get ledgerBluetoothPermissionRequired =>
      'Bluetooth permission is required to find your Ledger. Allow it in Settings, then try again.';

  @override
  String get ledgerBonsaiUpdateRequired =>
      'Update the Zcash app on your Ledger to use post-quantum addresses. Then reconnect and try again.';

  @override
  String get ledgerBtAccessAllowed =>
      'Permission is allowed. Try again when ready.';

  @override
  String get ledgerBtAccessBluetoothRequestable =>
      'Choose Allow access to connect to your Ledger. If no prompt appears, open Settings.';

  @override
  String get ledgerBtAccessBluetoothSettings =>
      'Allow Bluetooth access for Vizor in your device settings.';

  @override
  String get ledgerBtAccessKindLocation => 'Location';

  @override
  String get ledgerBtAccessLocationRequestable =>
      'This Android version needs location permission to find your Ledger. Choose Allow access, or open Settings if no prompt appears.';

  @override
  String get ledgerBtAccessLocationSettings =>
      'This Android version needs location permission to find your Ledger. Allow location access for Vizor in Settings.';

  @override
  String get ledgerBtAccessMacosSettings =>
      'Open System Settings > Privacy & Security > Bluetooth and allow access for Vizor.';

  @override
  String ledgerBtAccessRestricted(String kind) {
    return '$kind access is restricted by your device settings or administrator.';
  }

  @override
  String get ledgerBtAccessTurnOnBluetooth =>
      'Turn on Bluetooth, then check access again.';

  @override
  String get ledgerBtAccessTurnOnLocation =>
      'Turn on location services, then check access again.';

  @override
  String get ledgerBtCouldNotCheckAccess =>
      'Could not check access. Open Settings manually, then check again.';

  @override
  String get ledgerBtCouldNotOpenSettingsAllow =>
      'Could not open Settings. Open your device settings manually and allow access for Vizor.';

  @override
  String get ledgerBtCouldNotOpenSettingsRestricted =>
      'Could not open Settings. Open your device settings manually to review access for Vizor.';

  @override
  String get ledgerBtLabelAllowAccess => 'Allow access';

  @override
  String get ledgerBtLabelChecking => 'Checking access';

  @override
  String get ledgerBtLabelReconnect => 'Reconnect';

  @override
  String get ledgerBtMsgBluetoothNeeded =>
      'Vizor needs Bluetooth access to connect to your Ledger.';

  @override
  String get ledgerBtMsgChecking =>
      'Checking whether Vizor can connect to your Ledger.';

  @override
  String get ledgerBtMsgLocationNeeded =>
      'This Android version needs location access to find your Ledger.';

  @override
  String get ledgerBtMsgReady =>
      'Turn on your Ledger and unlock it to continue.';

  @override
  String get ledgerBtRestrictedGeneric =>
      'Check Vizor’s Bluetooth access in Settings. Device restrictions or your administrator may prevent changes.';

  @override
  String get ledgerBtRestrictedLocation =>
      'Check location access for Vizor in Settings. Device restrictions or your administrator may prevent changes.';

  @override
  String get ledgerBtRestrictedMacos =>
      'Check Privacy & Security > Bluetooth in System Settings. This restriction may need to be changed by your administrator.';

  @override
  String get ledgerBtRestrictedNearby =>
      'Check Nearby devices access for Vizor in Settings. Device restrictions or your administrator may prevent changes.';

  @override
  String get ledgerBtSheetAllowAddAccount =>
      'Allow Bluetooth access for Vizor in your phone settings to add your account.';

  @override
  String get ledgerBtSheetAllowContinue =>
      'Allow Bluetooth access for Vizor in your phone settings to continue.';

  @override
  String get ledgerBtSheetAllowSigning =>
      'Allow Bluetooth access for Vizor in your phone settings to continue signing.';

  @override
  String get ledgerBtSheetReadyAddAccount =>
      'Bluetooth is available. Unlock your Ledger to add your account.';

  @override
  String get ledgerBtSheetReadyContinue =>
      'Bluetooth is available. Unlock your Ledger to continue.';

  @override
  String get ledgerBtSheetReadySigning =>
      'Bluetooth is available. Unlock your Ledger to continue signing.';

  @override
  String get ledgerBtSheetTurnOnAddAccount =>
      'Turn on Bluetooth on your phone to add your account.';

  @override
  String get ledgerBtSheetTurnOnContinue =>
      'Turn on Bluetooth on your phone to continue.';

  @override
  String get ledgerBtSheetTurnOnSigning =>
      'Turn on Bluetooth on your phone to continue signing.';

  @override
  String get ledgerBtTitleAllowBluetooth => 'Allow Bluetooth access';

  @override
  String get ledgerBtTitleAllowBluetoothSettings =>
      'Allow Bluetooth in Settings';

  @override
  String get ledgerBtTitleAllowLocation => 'Allow location access';

  @override
  String get ledgerBtTitleAllowLocationSettings => 'Allow location in Settings';

  @override
  String get ledgerBtTitleChecking => 'Checking Bluetooth access';

  @override
  String get ledgerBtTitleReady => 'Ready to reconnect';

  @override
  String get ledgerBtTitleRestricted => 'Access is restricted';

  @override
  String get ledgerBtTitleTurnOnBluetooth => 'Turn on Bluetooth';

  @override
  String get ledgerBtTitleTurnOnLocation => 'Turn on location services';

  @override
  String get ledgerButtonCheckingAccount => 'Checking account';

  @override
  String get ledgerButtonConnecting => 'Connecting';

  @override
  String get ledgerButtonSearching => 'Searching';

  @override
  String get ledgerCancelFailed => 'Could not finish cancelling. Try again.';

  @override
  String get ledgerCancellingRequest => 'Cancelling request';

  @override
  String get ledgerCancellingTheRequest => 'Cancelling the Ledger request…';

  @override
  String get ledgerCapabilityMainnetOnly =>
      'Ledger is currently supported only for Zcash mainnet.';

  @override
  String get ledgerCapabilityUnsupportedPlatform =>
      'Ledger is supported on Vizor for macOS, Windows, Linux, iOS, and Android.';

  @override
  String get ledgerChangedKeepOne =>
      'Your Ledger changed. Keep one Ledger connected and try again.';

  @override
  String get ledgerCheckingBluetoothAccess => 'Checking Bluetooth access…';

  @override
  String get ledgerCheckingUsb => 'Checking USB connection…';

  @override
  String get ledgerChooseAnother => 'Choose another Ledger';

  @override
  String get ledgerChooseConnection => 'Choose connection';

  @override
  String get ledgerChooseDevice => 'Choose a device to continue.';

  @override
  String get ledgerChooseLedgerForAccount =>
      'Choose the Ledger you want to use for this account.';

  @override
  String get ledgerCleanupFailed => 'Could not finish cleanup. Try again.';

  @override
  String get ledgerComeBackFindLedger =>
      'Keep your Ledger unlocked, then select Find Ledger below.';

  @override
  String get ledgerComeBackFindMyLedger =>
      'Keep your Ledger unlocked, then select “Find my Ledger” below.';

  @override
  String get ledgerComeBackReconnect => 'Come back and reconnect';

  @override
  String get ledgerCompletePairingOpenZcash =>
      'Complete pairing if prompted, then open the Zcash app and approve sharing the viewing key.';

  @override
  String get ledgerConfirmOpeningZcash => 'Confirm opening Zcash on Ledger.';

  @override
  String get ledgerConnectForAccount => 'Connect the Ledger for this account.';

  @override
  String get ledgerConnectSubtitle => 'Prepare your Ledger wallet.';

  @override
  String get ledgerConnectUsbCable => 'Connect with a USB cable.';

  @override
  String ledgerConnectingTo(String device) {
    return 'Connecting to $device';
  }

  @override
  String get ledgerConnectionHelp => 'Connection help';

  @override
  String get ledgerConnectionRequiredBluetooth =>
      'Turn on and unlock your Ledger, then reconnect with Bluetooth.';

  @override
  String get ledgerConnectionRequiredUsb =>
      'Connect and unlock your Ledger with USB, then try again.';

  @override
  String get ledgerContinueSigning => 'Continue signing';

  @override
  String get ledgerCouldNotConnect => 'Could not connect Ledger';

  @override
  String get ledgerCouldNotStopSearchTryAgain =>
      'Could not stop the search. Try again.';

  @override
  String get ledgerDifferentFromSaved => 'Different from saved connection';

  @override
  String get ledgerDiscoveryErrorFallback => 'Try again.';

  @override
  String get ledgerDiscoveryErrorTitle => 'Could not connect to your Ledger';

  @override
  String get ledgerDiscoveryFailed =>
      'Vizor could not find Ledger devices. Try again.';

  @override
  String get ledgerEnableBluetoothNearby =>
      'Enable Bluetooth and keep Ledger nearby.';

  @override
  String get ledgerErrorAlreadyAdded =>
      'This Ledger account is already in Vizor.';

  @override
  String get ledgerErrorCannotReadCheckConnection =>
      'Vizor could not read this Ledger account. Check the connection and try again.';

  @override
  String ledgerErrorCannotReadWithInstruction(String instruction) {
    return 'Vizor could not read this Ledger account. $instruction Then try again.';
  }

  @override
  String ledgerErrorConnectAndUnlock(String instruction) {
    return 'Connect and unlock your Ledger. $instruction';
  }

  @override
  String ledgerErrorUnlock(String instruction) {
    return 'Unlock your Ledger. $instruction';
  }

  @override
  String get ledgerErrorViewingKeyDeclined =>
      'The viewing key request was declined on Ledger. Try again when you’re ready.';

  @override
  String get ledgerErrorViewingKeyRejected =>
      'The viewing-key request was rejected on your Ledger.';

  @override
  String ledgerFailureMsgAppUpdateRequired(String version) {
    return 'Update your Ledger and its Zcash app to $version or newer in Ledger Wallet.';
  }

  @override
  String get ledgerFailureMsgBusy =>
      'Your Ledger is busy. Try again in a moment.';

  @override
  String get ledgerFailureMsgCancelledTryAgain =>
      'Request cancelled. Try again when ready.';

  @override
  String get ledgerFailureMsgCheckOpenZcash =>
      'Check your Ledger and open the Zcash app, then try again.';

  @override
  String get ledgerFailureMsgDeclined =>
      'Declined on your Ledger. Try again when ready.';

  @override
  String get ledgerFailureMsgGiftCardRejected =>
      'Your Ledger couldn’t accept this request. Create a new gift card. Nothing was sent.';

  @override
  String get ledgerFailureMsgGiftCardTooLarge =>
      'Too large for your Ledger. Create a gift card with a smaller amount.';

  @override
  String get ledgerFailureMsgInstallZcash =>
      'Install the Zcash app with Ledger Wallet.';

  @override
  String get ledgerFailureMsgMemoHashUnsupported =>
      'Update the Ledger Zcash app to sign non-English memos';

  @override
  String get ledgerFailureMsgMigrationTooLarge =>
      'This migration transaction is too large for your Ledger to sign.';

  @override
  String get ledgerFailureMsgOpenZcash => 'Open the Zcash app on your Ledger.';

  @override
  String get ledgerFailureMsgOrchardChange =>
      'Ledger can\'t sign a transaction that keeps change in Orchard. Migrate your Orchard balance to Ironwood first.';

  @override
  String get ledgerFailureMsgPaymentTooLarge =>
      'Start a new payment. Don’t send a smaller amount to this address.';

  @override
  String get ledgerFailureMsgReconnectUnlock =>
      'Reconnect and unlock your Ledger.';

  @override
  String get ledgerFailureMsgRejectedNewRequest =>
      'Your Ledger couldn’t accept this request. Create a new one. Nothing was sent.';

  @override
  String get ledgerFailureMsgReopenZcash => 'Close and reopen the Zcash app.';

  @override
  String get ledgerFailureMsgReviewRefused =>
      'The transaction was declined or your Ledger could not verify it. Check the message on your Ledger before trying again.';

  @override
  String get ledgerFailureMsgSaplingRecipient =>
      'Your Ledger can’t send to a Sapling address. Create a new request.';

  @override
  String get ledgerFailureMsgSetPin =>
      'Set up a PIN on your Ledger, then try again.';

  @override
  String get ledgerFailureMsgShieldTooLarge =>
      'Too many inputs for your Ledger. Try again. Nothing was shielded.';

  @override
  String get ledgerFailureMsgSwapTooLarge =>
      'Start a new swap with a smaller amount. This one is discarded.';

  @override
  String get ledgerFailureMsgTooManyInputs =>
      'Too many inputs for your Ledger. Try a smaller amount.';

  @override
  String get ledgerFailureMsgUnexpected =>
      'Unexpected Ledger error. Reopen the Zcash app and try again.';

  @override
  String ledgerFailureMsgUnexpectedWithCode(String code) {
    return 'Unexpected Ledger error$code. Reopen the Zcash app and try again.';
  }

  @override
  String get ledgerFailureMsgUnlock => 'Unlock your Ledger, then try again.';

  @override
  String get ledgerFailureMsgUnsupportedTxType =>
      'Your Ledger can’t sign this transaction type. Create a new request.';

  @override
  String ledgerFailureMsgUpdateZcash(String version) {
    return 'Update the Zcash app to $version or newer.';
  }

  @override
  String get ledgerFailureMsgViewingKeyRejected =>
      'Your Ledger couldn’t accept this viewing-key request. Check the account number.';

  @override
  String get ledgerFailureMsgVoteRejected =>
      'Your Ledger couldn’t accept this vote request. Your vote was not signed.';

  @override
  String get ledgerFailureMsgVoteTooLarge =>
      'This vote is too large for your Ledger to sign.';

  @override
  String get ledgerFailureMsgWrongLedger =>
      'Connect the Ledger that holds this account.';

  @override
  String get ledgerFailureTitleBusy => 'Ledger is busy';

  @override
  String get ledgerFailureTitleCancelled => 'Request cancelled';

  @override
  String get ledgerFailureTitleError => 'Ledger error';

  @override
  String get ledgerFailureTitleFailed => 'Request failed';

  @override
  String get ledgerFailureTitleLocked => 'Ledger locked';

  @override
  String get ledgerFailureTitleNotReachable => 'Ledger not reachable';

  @override
  String get ledgerFailureTitleOpenZcash => 'Open the Zcash app';

  @override
  String get ledgerFailureTitlePinRequired => 'PIN required';

  @override
  String get ledgerFailureTitleRejected => 'Request not accepted';

  @override
  String get ledgerFailureTitleReopenZcash => 'Reopen the Zcash app';

  @override
  String get ledgerFailureTitleTooLarge => 'Request too large';

  @override
  String get ledgerFailureTitleUpdateZcash => 'Update the Zcash app';

  @override
  String get ledgerFailureTitleWrongLedger => 'Wrong Ledger';

  @override
  String get ledgerFailureTitleZcashMissing => 'Zcash app missing';

  @override
  String get ledgerFind => 'Find Ledger';

  @override
  String get ledgerFindMyLedger => 'Find my Ledger';

  @override
  String get ledgerFollowPromptsOnLedger => 'Follow the prompts on Ledger.';

  @override
  String get ledgerHelpChecksCloseOtherApps =>
      'Close other wallet apps and disconnect Ledger from other phones or computers.';

  @override
  String get ledgerHelpChecksHomeScreen =>
      'Leave Ledger on its home screen. Open the Zcash app when Vizor asks.';

  @override
  String get ledgerHelpChecksUnlockClose =>
      'Unlock Ledger, turn on Bluetooth, and keep it close to your phone.';

  @override
  String get ledgerHelpChooseModel => 'Choose your model';

  @override
  String get ledgerHelpFindInPhoneBluetooth =>
      'Find your Ledger in your phone’s Bluetooth settings.';

  @override
  String get ledgerHelpForgetAndroid =>
      'Bluetooth settings > the settings button next to your Ledger > Forget or Unpair';

  @override
  String get ledgerHelpForgetIos =>
      'Settings > Bluetooth > the info button next to your Ledger > Forget This Device';

  @override
  String get ledgerHelpKeepUnlockedHome =>
      'Keep Ledger unlocked with Bluetooth on, and leave it on its home screen.';

  @override
  String get ledgerHelpModelLabel => 'Ledger model';

  @override
  String get ledgerHelpNanoXConfirm =>
      'Confirm on Ledger and enter your PIN on the device.';

  @override
  String get ledgerHelpNanoXControls =>
      'Unlock Ledger. Hold both buttons to open its controls, then choose:';

  @override
  String get ledgerHelpNanoXMenuPath => 'Settings > Security > Reset pairings';

  @override
  String get ledgerHelpNanoXName =>
      'On your Nano X, hold both buttons for 2 seconds, then find Device Name.';

  @override
  String get ledgerHelpNextPhoneSettings => 'Next: phone settings';

  @override
  String get ledgerHelpNextSearchInVizor => 'Next: search in Vizor';

  @override
  String get ledgerHelpNextSearchTitle => 'Find your Ledger';

  @override
  String get ledgerHelpNotResetDevice =>
      'Use the Bluetooth pairing option, not Reset device. Your wallet and accounts stay unchanged.';

  @override
  String get ledgerHelpOpenBluetoothSettings => 'Open Bluetooth settings';

  @override
  String ledgerHelpOtherModelName(String model) {
    return 'On your $model, check Settings > Name.';
  }

  @override
  String get ledgerHelpRemovePairingOnLedger =>
      'Remove the saved pairing on Ledger, then remove it on your phone.';

  @override
  String get ledgerHelpRestartBothGuide =>
      'If it still does not appear, restart both devices and check Ledger’s official Bluetooth troubleshooting guide.';

  @override
  String get ledgerHelpSearchSelectOpenZcash =>
      'Search in Vizor and select your Ledger. Open the Zcash app when Vizor asks.';

  @override
  String get ledgerHelpSelectModelHint =>
      'Select your model to see its pairing removal instructions.';

  @override
  String get ledgerHelpShortIdName =>
      'If you haven’t named your Ledger, it may appear as a short ID, such as 01AB. Otherwise, look for the name you set.';

  @override
  String get ledgerHelpSkipIfNotListed =>
      'If Ledger is not listed, skip this step and continue.';

  @override
  String ledgerHelpStepBackInVizor(String step) {
    return 'Step $step of 3 · Back in Vizor';
  }

  @override
  String ledgerHelpStepOnLedger(String step) {
    return 'Step $step of 3 · On your Ledger';
  }

  @override
  String ledgerHelpStepOnPhone(String step) {
    return 'Step $step of 3 · On your phone';
  }

  @override
  String get ledgerHelpStillNotShowing => 'Still not showing?';

  @override
  String get ledgerHelpTouchControls =>
      'Unlock Ledger. From its home screen, tap the settings icon, then choose:';

  @override
  String get ledgerHelpTouchMenuPath => 'Bluetooth > Remove pairing';

  @override
  String get ledgerHelpTryRestart =>
      'Try restarting Ledger. If it stays missing, removing the saved Bluetooth pairing on both devices may help.';

  @override
  String ledgerKeepAppOpen(String appName) {
    return 'Keep $appName open.';
  }

  @override
  String get ledgerKeepConnectedUntilCancelled =>
      'Keep Ledger connected until the current request is cancelled.';

  @override
  String get ledgerKeepConnectedWhileChecking =>
      'Keep Ledger connected while Vizor checks the app.';

  @override
  String get ledgerKeepItOpen => 'Keep it open on your Ledger.';

  @override
  String get ledgerKeepNearbyUnlocked =>
      'Keep your Ledger nearby and unlocked, with Bluetooth turned on.';

  @override
  String get ledgerKeepNearbyUnlockedShort =>
      'Keep your Ledger nearby and unlocked.';

  @override
  String get ledgerKeepZcashOpen => 'Keep Zcash open.';

  @override
  String get ledgerMacosBluetoothPrompt =>
      'macOS may ask for Bluetooth access. If prompted, allow access for Vizor.';

  @override
  String get ledgerMismatchChooseHolder =>
      'Choose the Ledger that holds this account. Your saved connection has not changed.';

  @override
  String get ledgerMismatchChooseHolderMobile =>
      'Choose the Ledger that holds this account. Your saved connection hasn’t changed.';

  @override
  String get ledgerMismatchConnectHolder =>
      'Connect the Ledger that holds this account. Your saved connection hasn’t changed.';

  @override
  String get ledgerMobileAnotherRequestActive =>
      'Another Ledger request is still active. Complete or reject it on your Ledger, then try again.';

  @override
  String get ledgerMobileCheckBluetoothBelow =>
      'Check Bluetooth access below, then try connecting to your Ledger again.';

  @override
  String get ledgerMobileConnectionFailed => 'Ledger mobile connection failed.';

  @override
  String get ledgerMobileConnectionLost =>
      'The Bluetooth connection to your Ledger was lost or could not be established. Turn on and unlock your Ledger, keep it nearby, then try again.';

  @override
  String get ledgerMobileDiscoveryFailed => 'Ledger discovery failed.';

  @override
  String get ledgerMobileEmptyResponse => 'Ledger returned an empty response.';

  @override
  String get ledgerMobilePairingInvalid =>
      'Your Bluetooth pairing is no longer valid. Forget this Ledger in your device’s Bluetooth settings, then reconnect.';

  @override
  String get ledgerMobilePairingNotCompleted =>
      'Bluetooth pairing was not completed. Reconnect your Ledger and approve the pairing request, then try again.';

  @override
  String get ledgerMobileRequestCancelled =>
      'The Ledger request was cancelled. Try again when ready.';

  @override
  String get ledgerMobileRequestRejected =>
      'The request was rejected on your Ledger. Try again when ready.';

  @override
  String get ledgerMobileTurnOnBluetooth =>
      'Turn on Bluetooth, then try again.';

  @override
  String get ledgerMobileTurnOnLocation =>
      'Turn on location services to find your Ledger on this Android version, then try again.';

  @override
  String get ledgerMobileUnavailable =>
      'Vizor could not reach your Ledger. Make sure it is on, unlocked and nearby, then try again.';

  @override
  String get ledgerMobileUnknownDiscoveryEvent =>
      'Ledger discovery returned an unknown event.';

  @override
  String get ledgerNoDevicesFound => 'No Ledger devices found';

  @override
  String get ledgerNoDevicesFoundHint =>
      'Check that your Ledger is unlocked and try again.';

  @override
  String get ledgerNoneFoundDesktop =>
      'No Ledger found. Unlock Ledger, enable Bluetooth and keep it nearby. Then search again.';

  @override
  String get ledgerOnYourLedger => 'On your Ledger';

  @override
  String ledgerOpenAppInstruction(String appName) {
    return 'Open the $appName app';
  }

  @override
  String ledgerOpenAppOnLedger(String appName) {
    return 'Open the $appName app on your Ledger.';
  }

  @override
  String get ledgerOpenBluetoothSettingsManually =>
      'Open Bluetooth settings manually to remove the old pairing.';

  @override
  String get ledgerOpenZcashThenTryAgain =>
      'Open the Zcash app, then try again.';

  @override
  String get ledgerOpeningConnectionHelp => 'Opening connection help…';

  @override
  String get ledgerPairingNoLongerRecognized =>
      'Your Ledger no longer recognizes this Bluetooth pairing.';

  @override
  String get ledgerPairingNoLongerRecognizedRemove =>
      'Your Ledger no longer recognizes this Bluetooth pairing. Remove the old pairing, then reconnect.';

  @override
  String ledgerProcedureStep(String step, String total) {
    return 'Step $step of $total';
  }

  @override
  String ledgerProcedureStepComplete(String step, String total) {
    return 'Step $step of $total, complete';
  }

  @override
  String get ledgerReadinessAppNotVerified =>
      'Vizor could not verify the Ledger Zcash app. Try again.';

  @override
  String get ledgerReadinessCouldNotPrepare =>
      'Vizor could not prepare the Ledger Zcash app. Try again.';

  @override
  String get ledgerReadinessOpenZcashApp =>
      'Open the Zcash app on your Ledger, then try again.';

  @override
  String get ledgerReadinessOperationCancelled =>
      'Ledger operation was cancelled.';

  @override
  String get ledgerReadinessReconnectUnlockTryAgain =>
      'Reconnect and unlock your Ledger, then try again.';

  @override
  String ledgerReadinessUpdateApp(String version) {
    return 'Update the Ledger Zcash app to version $version or newer.';
  }

  @override
  String get ledgerReadinessUsbPermission =>
      'Connect and unlock your Ledger over USB. If it is connected, install the Ledger udev rules on Linux, then unplug and reconnect it.';

  @override
  String get ledgerReadyContinueSigning =>
      'Your Ledger is ready. Continue signing when you’re ready.';

  @override
  String get ledgerReadyReviewOnLedger =>
      'Continue when you’re ready to review the transaction on your Ledger.';

  @override
  String get ledgerReconnectTitle => 'Reconnect Ledger';

  @override
  String get ledgerRemoveOldPairing => 'Remove the old pairing';

  @override
  String get ledgerRemovePairingIos =>
      'Open Settings > Bluetooth. If your Ledger is listed, tap its info button and forget the device.';

  @override
  String get ledgerRemovePairingMacos =>
      'Open System Settings > Bluetooth. If your Ledger is listed, remove its saved pairing.';

  @override
  String get ledgerRemovePairingOther =>
      'Open Bluetooth settings. If your Ledger is listed, remove its saved pairing.';

  @override
  String get ledgerResetBluetoothPairing => 'Reset Bluetooth pairing';

  @override
  String get ledgerReturningToOptions => 'Returning to connection options…';

  @override
  String get ledgerSavedFindAgain =>
      'This Ledger matches your account. Find it again to continue.';

  @override
  String get ledgerSavedMatchesFindAgain =>
      'This Ledger matches your account and is now saved. Find it again to continue.';

  @override
  String get ledgerSavingVerified =>
      'Your account matches. Saving the verified connection.';

  @override
  String get ledgerSearchAgain => 'Search again';

  @override
  String get ledgerSearchTakesAWhile => 'This can take a few seconds.';

  @override
  String get ledgerSearchingDevices => 'Searching for Ledger devices…';

  @override
  String get ledgerSearchingNearby => 'Searching for nearby Ledgers…';

  @override
  String get ledgerSelectYourLedger => 'Select your Ledger.';

  @override
  String get ledgerSheetAddFailedTitle => 'Could not add Ledger account';

  @override
  String get ledgerSheetCancelFailedTitle => 'Could not cancel Ledger request';

  @override
  String get ledgerSheetDeclinedTitle => 'Request declined';

  @override
  String get ledgerSigningApproveNextSeparately =>
      'You will approve the next transaction separately.';

  @override
  String get ledgerSigningApproveOrReject =>
      'Approve to sign, or reject to cancel.';

  @override
  String get ledgerSigningApproveToSign => 'Approve to sign.';

  @override
  String get ledgerSigningApproveToSignNext =>
      'Approve to sign.\n\nYou will approve the next transaction separately.';

  @override
  String get ledgerSigningApprovedFinishing =>
      'Approved on Ledger. Vizor is finishing the transaction.';

  @override
  String get ledgerSigningChangeConnection => 'Change connection';

  @override
  String get ledgerSigningCheckAmountRecipient =>
      'When prompted, check the amount and recipient on Ledger.';

  @override
  String get ledgerSigningCloseSemantics => 'Close Ledger';

  @override
  String get ledgerSigningConfirmRequestReconnect =>
      'Confirm the request on your Ledger. Vizor will reconnect automatically.';

  @override
  String get ledgerSigningDeclined =>
      'Signing was declined on Ledger. Try again when you’re ready.';

  @override
  String get ledgerSigningFinishingRequest => 'Finishing the Ledger request.';

  @override
  String get ledgerSigningKeepLedgerConnected => 'Keep Ledger connected.';

  @override
  String get ledgerSigningKeepOpenWhileCancelling =>
      'Keep Vizor open while the Ledger request is cancelled.';

  @override
  String get ledgerSigningKeepVizorOpen => 'Keep Vizor open.';

  @override
  String get ledgerSigningKeepVizorOpenShort => 'Keep Vizor open';

  @override
  String get ledgerSigningMsgPreparing =>
      'Please wait while Vizor prepares your transaction.';

  @override
  String get ledgerSigningMsgReviewing =>
      'Review and approve when prompted on your Ledger.';

  @override
  String ledgerSigningMsgSending(String wait) {
    return '$wait Keep your Ledger connected.';
  }

  @override
  String get ledgerSigningSaving => 'Saving the signed transaction.';

  @override
  String get ledgerSigningStatusCheckingDevice => 'Checking device';

  @override
  String get ledgerSigningStatusOpeningZcash => 'Opening Zcash';

  @override
  String get ledgerSigningStatusPreparing => 'Preparing to sign';

  @override
  String get ledgerSigningStatusReview => 'Review on device';

  @override
  String get ledgerSigningStatusWaitingApproval => 'Waiting for your approval';

  @override
  String get ledgerSigningStepFinish => 'Finish transaction';

  @override
  String get ledgerSigningStepPrepare => 'Prepare transaction';

  @override
  String get ledgerSigningStepReview => 'Review on Ledger';

  @override
  String get ledgerSigningTitleConfirmOnLedger => 'Confirm on your Ledger';

  @override
  String get ledgerSigningTitleFinishing => 'Finishing transaction';

  @override
  String get ledgerSigningTitlePreparing => 'Preparing transaction';

  @override
  String get ledgerSigningTitleReviewing => 'Check your Ledger';

  @override
  String get ledgerSigningTitleSending => 'Processing with Ledger';

  @override
  String get ledgerSigningTitleSendingTx => 'Sending transaction';

  @override
  String get ledgerSigningTitleSign => 'Sign transaction';

  @override
  String ledgerSigningTransactionProgress(String current, String total) {
    return 'Transaction $current of $total';
  }

  @override
  String get ledgerSigningWaitInstruction =>
      'Ledger is preparing to sign. It may seem unresponsive for a few seconds.';

  @override
  String get ledgerStatusFollowPrompts => 'Follow the prompts on your Ledger';

  @override
  String get ledgerStatusOpeningBluetoothSettings =>
      'Opening Bluetooth settings…';

  @override
  String get ledgerStatusSavingConnection => 'Saving connection…';

  @override
  String get ledgerStatusSearchingNearby => 'Searching nearby…';

  @override
  String get ledgerStatusStillSearching => 'Still searching nearby…';

  @override
  String get ledgerStepApproveAccountKeys => 'Approve key sharing';

  @override
  String get ledgerStepApproveViewingKey => 'Approve viewing key';

  @override
  String ledgerStepOpenApp(String appName) {
    return 'Open $appName';
  }

  @override
  String get ledgerStepOpenZcash => 'Open Zcash';

  @override
  String get ledgerStopSearchFailedHelp =>
      'Could not stop the search. Try opening connection help again.';

  @override
  String get ledgerStoppingSearch => 'Stopping search';

  @override
  String get ledgerSupportedDevices => 'Supported devices';

  @override
  String get ledgerTitleConnectingToLedger => 'Connecting to your Ledger';

  @override
  String get ledgerTitleFindingLedger => 'Finding your Ledger';

  @override
  String get ledgerTitleLedgerConnected => 'Your Ledger is connected';

  @override
  String get ledgerTitleLedgerSaved => 'Ledger saved';

  @override
  String get ledgerTitleMismatch => 'This Ledger doesn’t match';

  @override
  String get ledgerTitlePairAgain => 'Pair your Ledger again';

  @override
  String get ledgerTitleSavingConnection => 'Saving your connection';

  @override
  String get ledgerTitleSelectYourLedger => 'Select your Ledger';

  @override
  String get ledgerTransportBluetooth => 'Bluetooth';

  @override
  String get ledgerTransportUsb => 'USB';

  @override
  String get ledgerUnlockBluetoothNearby =>
      'Unlock Ledger, turn on Bluetooth, and keep it nearby.';

  @override
  String get ledgerUnlockEnableBluetoothNearby =>
      'Unlock Ledger, enable Bluetooth and keep it nearby.';

  @override
  String get ledgerUnlockOpenZcashApprove =>
      'Unlock your Ledger and open the Zcash app. Approve opening it if prompted.';

  @override
  String get ledgerUnlockWithPin => 'Unlock with your PIN.';

  @override
  String get ledgerUsbApproveOpening =>
      'Approve opening the Zcash app on your Ledger.';

  @override
  String get ledgerUsbCheckCableOpenApp =>
      'Check the USB cable, unlock your Ledger, and open the Zcash app.';

  @override
  String get ledgerUsbConnectUnlockOpen =>
      'Connect your Ledger with a USB cable, unlock it, and open the Zcash app.';

  @override
  String get ledgerUsbConnection => 'USB connection';

  @override
  String get ledgerUsbCouldNotOpen =>
      'Vizor found your Ledger but could not open it. Close other wallet apps that use the Ledger, reconnect it, then try again.';

  @override
  String get ledgerUsbCouldNotStart =>
      'Vizor could not start USB access for your Ledger. Reconnect the device, then try again.';

  @override
  String ledgerUsbInterrupted(String instruction) {
    return 'The USB connection to your Ledger was interrupted. Reconnect and unlock your Ledger. $instruction';
  }

  @override
  String get ledgerUsbPermissionLinux =>
      'Vizor cannot access your Ledger over USB. Install Ledger\'s udev rules for Linux (github.com/LedgerHQ/udev-rules), then reconnect your Ledger and try again.';

  @override
  String get ledgerUsbPermissionOther =>
      'Vizor cannot access your Ledger over USB. Check USB device permissions, then reconnect and try again.';

  @override
  String get ledgerVerifyingNewDevice =>
      'Complete pairing if prompted, then approve sharing your viewing key.';

  @override
  String get ledgerVerifyingSavedDevice =>
      'Unlock Ledger and confirm opening Zcash if prompted.';

  @override
  String get ledgerVizorCheckingZcash => 'Vizor is checking the Zcash app.';

  @override
  String get ledgerWaitingForApproval => 'Waiting for approval…';

  @override
  String get lockBodyPaused => 'Sync paused. Unlock Vizor to continue.';

  @override
  String get lockBodySynced => 'Synced successfully. Unlock Vizor to continue.';

  @override
  String lockCheckingBalance(String lineBreak) {
    return 'Checking${lineBreak}balance…';
  }

  @override
  String get lockCheckingPasscode => 'Checking passcode...';

  @override
  String get lockConfirmPasscodeSemantics => 'Confirm passcode to unlock Vizor';

  @override
  String get lockSyncCompleteTitle => 'Sync Complete';

  @override
  String get lockSyncPausedSemantics => 'Vizor sync is paused';

  @override
  String get lockSyncPausedTitle => 'Sync paused';

  @override
  String get lockSyncSlowedHeat => 'Slowed down so your phone can cool';

  @override
  String get lockSyncSlowedLowPowerMode =>
      'Turn off Low Power Mode to sync faster';

  @override
  String get lockSyncSlowedPowerSaving =>
      'Turn off power saving to sync faster';

  @override
  String get lockSyncingMessage => 'Vizor is syncing';

  @override
  String get lockSyncingNewBlocks => 'Syncing new blocks…';

  @override
  String get lockSyncingNewBlocksSemantics => 'Syncing new blocks';

  @override
  String get lockUnlockToContinue => 'Unlock to continue';

  @override
  String get lockUnlockToContinueBody => 'Unlock Vizor to continue';

  @override
  String get lockUnlockToContinuePausedBody => 'Unlock Vizor to continue.';

  @override
  String migrationAboutMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '~$count minutes',
      one: '~1 minute',
    );
    return '$_temp0';
  }

  @override
  String get migrationAnalyzingBalance => 'Analyzing your balance...';

  @override
  String get migrationAnalyzingCaption =>
      'Vizor is working hard to find a perfect balance\nof safety, privacy, and speed for your migration';

  @override
  String get migrationAnalyzingFindingBatches => 'Finding private batches...';

  @override
  String get migrationAnalyzingPreparingPlan =>
      'Preparing your migration plan...';

  @override
  String get migrationAnalyzingSemanticsLabel =>
      'Preparing private migration plan';

  @override
  String get migrationBackAbout => 'About Migration';

  @override
  String get migrationBackHome => 'Back home';

  @override
  String get migrationBackHowItWorks => 'How Migration Works';

  @override
  String get migrationBackOptions => 'Migration Options';

  @override
  String get migrationBatchBroadcasting => 'Broadcasting...';

  @override
  String migrationBatchCardTitle(String number, String count) {
    return 'Batch #$number ($count notes)';
  }

  @override
  String get migrationBatchConfirming => 'Confirming...';

  @override
  String migrationBlockHeight(String height) {
    return 'Block $height';
  }

  @override
  String migrationBlocksEstimate(String blocks) {
    return '~$blocks blocks';
  }

  @override
  String migrationBroadcastApproxInHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '~in $count hrs',
      one: '~in 1 hr',
    );
    return '$_temp0';
  }

  @override
  String migrationBroadcastApproxInMinutes(int count) {
    return '~in $count min';
  }

  @override
  String get migrationBroadcastConfirmed => 'Confirmed';

  @override
  String get migrationBroadcastDueNow => 'Due now';

  @override
  String migrationBroadcastInHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'in $count hrs',
      one: 'in 1 hr',
    );
    return '$_temp0';
  }

  @override
  String migrationBroadcastInMinutes(int count) {
    return 'in $count min';
  }

  @override
  String get migrationBroadcastSubmitted => 'Submitted';

  @override
  String get migrationCarouselPreparationLabel =>
      'Migration preparation information';

  @override
  String get migrationCarouselProgressLabel => 'Migration information';

  @override
  String get migrationCompleteBody =>
      'Migration completed successfully and you can\nspend your funds as usual.';

  @override
  String get migrationCompleteRemainder =>
      'You can move the remaining Orchard balance in Settings → Account.';

  @override
  String migrationCompleteTitle(String amount) {
    return 'Your\n$amount ZEC\nare on Ironwood!';
  }

  @override
  String get migrationContinueMigration => 'Continue migration';

  @override
  String get migrationContinuing => 'Continuing...';

  @override
  String get migrationCtaStart => 'Migrate to Ironwood Pool';

  @override
  String get migrationCurrentBatch => 'Current Batch';

  @override
  String migrationDurationDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '~$count days',
      one: '~1 day',
    );
    return '$_temp0';
  }

  @override
  String migrationDurationHalfHours(String hours) {
    return '~$hours.5 hrs';
  }

  @override
  String migrationDurationHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '~$count hrs',
      one: '~1 hr',
    );
    return '$_temp0';
  }

  @override
  String migrationDurationMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '~$count mins',
      one: '~1 min',
    );
    return '$_temp0';
  }

  @override
  String get migrationErrorBroadcast =>
      'Couldn\'t broadcast the migration transaction. Try again.';

  @override
  String get migrationErrorContinue =>
      'Couldn\'t continue migration. Try again.';

  @override
  String get migrationErrorLedgerExcluded =>
      'Ledger private migration is excluded because the current flow requires batched signing.';

  @override
  String get migrationErrorPlanChanged =>
      'The amount or fee changed. Review the updated details.';

  @override
  String get migrationErrorStart => 'Couldn\'t start migration. Try again.';

  @override
  String get migrationErrorUnlockBeforeContinue =>
      'Unlock Vizor before continuing migration.';

  @override
  String get migrationErrorUnlockBeforeStart =>
      'Unlock Vizor before starting migration.';

  @override
  String get migrationErrorWaitForSync =>
      'Wait for sync to finish, then try again.';

  @override
  String get migrationEstimateAfterSigning => 'After signing';

  @override
  String get migrationEstimateComplete => 'Complete';

  @override
  String migrationEstimateIn(String estimate) {
    return 'in $estimate';
  }

  @override
  String migrationEstimateInDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'in ~$count days',
      one: 'in ~1 day',
    );
    return '$_temp0';
  }

  @override
  String migrationEstimateInHours(String hours) {
    return 'in ~$hours hours';
  }

  @override
  String migrationEstimateInMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'in ~$count minutes',
      one: 'in ~1 minute',
    );
    return '$_temp0';
  }

  @override
  String get migrationEstimateInOneHour => 'in ~1 hour';

  @override
  String get migrationEstimatedArrivalTime => 'Estimated arrival time';

  @override
  String get migrationExpectKeepRunningBody =>
      'Your computer needs to be unlocked with Vizor running so we can send the next migration transaction';

  @override
  String get migrationExpectLongBody =>
      'Ironwood migrations can take anywhere from several hours up to a couple days depending on your migration amount.';

  @override
  String get migrationExpectLongTitle => 'Migrations can take a long time';

  @override
  String get migrationExpectSpendBody =>
      'Each confirmed Ironwood amount is available to spend while the rest of the migration continues.';

  @override
  String get migrationExpectSpendTitle => 'You can spend as funds arrive';

  @override
  String get migrationExpectTitle => 'What to expect';

  @override
  String get migrationExpectVpnBody =>
      'We recommend running the migration behind a trusted VPN or network privacy layer.';

  @override
  String get migrationExpectVpnTitle => 'Use a VPN for extra privacy';

  @override
  String get migrationFlowTitle => 'Ironwood Migration';

  @override
  String get migrationHowDelayedBody =>
      'Vizor slowly sends parts at staggered intervals across multiple batches to reduce traceability.';

  @override
  String get migrationHowDelayedTitle => 'Delayed and randomized migrations';

  @override
  String get migrationHowFrozenBody =>
      'You need to migrate your existing shielded balance to Ironwood before you can spend it.';

  @override
  String get migrationHowFrozenTitle =>
      'Orchard (legacy shielded) balance is frozen';

  @override
  String get migrationHowPreparationBody =>
      'Vizor splits your total balance into many smaller notes (e.g. 0.1 ZEC / 1 ZEC / 5 ZEC) before migrating.';

  @override
  String get migrationHowPreparationTitle => 'Pre-migration preparations';

  @override
  String migrationHowStepLabel(String number) {
    return 'Step $number';
  }

  @override
  String migrationHowStepSemanticsCurrent(
    String number,
    String total,
    String title,
    String body,
  ) {
    return 'Migration step $number of $total. $title. $body';
  }

  @override
  String migrationHowStepSemanticsShow(String number, String total) {
    return 'Show migration step $number of $total';
  }

  @override
  String get migrationHowTitle => 'How the Migration Works';

  @override
  String get migrationImmediateAuthoriseAnyway => 'Authorise anyway';

  @override
  String get migrationImmediateAuthorising => 'Authorising…';

  @override
  String get migrationImmediateAuthorisingSemantics => 'Authorising migration';

  @override
  String get migrationImmediateConsiderOther => 'Consider another option';

  @override
  String get migrationImmediateFees => 'Fees (estimate)';

  @override
  String get migrationImmediateOptional =>
      'Moving your remaining Orchard balance is optional.';

  @override
  String get migrationImmediateRetryCalculation => 'Retry calculation';

  @override
  String get migrationImmediateReviewTitle => 'Review Migration Plan';

  @override
  String migrationImmediateTradeoffBody(String amount, String highlight) {
    return 'The amount ($amount) and timing of this transaction are public and $highlight.';
  }

  @override
  String get migrationImmediateTradeoffHighlight =>
      'easier to associate with your wallet';

  @override
  String get migrationImmediateTradeoffLedger =>
      '\nPrivate migration is not available for Ledger accounts.';

  @override
  String get migrationImmediateTradeoffPrivate =>
      '\nConsider choosing a Private Migration option.';

  @override
  String get migrationImmediateTradeoffTitle => 'Privacy trade-off';

  @override
  String get migrationImmediateTransactionTime => 'Est. transaction time';

  @override
  String get migrationImmediateUnavailable => 'Unavailable';

  @override
  String migrationInMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '~in $count minutes',
      one: '~in 1 minute',
    );
    return '$_temp0';
  }

  @override
  String get migrationIntroAnnouncement => 'Official Announcement';

  @override
  String get migrationIntroBadge => 'Zcash Network Upgrade';

  @override
  String migrationIntroBody(String amount) {
    return 'Your $amount ZEC is currently in Orchard.\nTo keep using these funds for shielded payments, you will need to move them to Ironwood. You will review the migration plan before any funds move.';
  }

  @override
  String get migrationIntroTagline => 'A new shielded pool for Zcash.';

  @override
  String get migrationKeystoneApplyingSignature =>
      'Applying the Keystone signature.';

  @override
  String get migrationKeystoneApplyingToPlan =>
      'Applying the Keystone signature to your migration plan.';

  @override
  String get migrationKeystoneBackToReview => 'Back to review';

  @override
  String get migrationKeystoneBackToStatus => 'Back to status';

  @override
  String get migrationKeystoneBeginSigning => 'Begin signing';

  @override
  String get migrationKeystoneCameraAccess =>
      'Allow camera access to scan the signed Keystone QR.';

  @override
  String get migrationKeystoneCameraOnly =>
      'Keystone migration signing uses camera QR scanning only. Connect a camera and try again.';

  @override
  String get migrationKeystoneCancelFailed =>
      'Could not cancel the signing request. Try again.';

  @override
  String get migrationKeystoneClickToEnlarge => 'Click QR to enlarge';

  @override
  String get migrationKeystoneConfirmTitle => 'Confirm Migration with Keystone';

  @override
  String get migrationKeystoneEnlargeQr => 'Enlarge Keystone request QR';

  @override
  String get migrationKeystoneEnlargedQr => 'Enlarged Keystone request QR';

  @override
  String get migrationKeystoneFirmwareUpdate =>
      'Update Keystone firmware to sign Ironwood migrations, then try again.';

  @override
  String get migrationKeystoneMobileTitle => 'Keystone migration';

  @override
  String get migrationKeystoneNotKeystone =>
      'Use a Keystone account to sign this migration.';

  @override
  String get migrationKeystoneOpenSignedQr =>
      'Open the signed migration QR on Keystone, then scan again.';

  @override
  String get migrationKeystonePlanBody =>
      'Each round uses one animated request QR and one signed response QR.';

  @override
  String get migrationKeystonePlanTitle => 'Keystone signing plan';

  @override
  String get migrationKeystonePrepareFailed =>
      'Keystone signing could not be prepared. Try again.';

  @override
  String get migrationKeystonePreparingQr => 'Preparing QR codes...';

  @override
  String get migrationKeystoneProofFailed =>
      'Vizor could not prepare local proofs. Go back and prepare this request again.';

  @override
  String get migrationKeystoneProofWaiting =>
      'Signature captured. Vizor is still preparing local proofs. Keep this screen open.';

  @override
  String migrationKeystoneProofWaitingProgress(String ready, String total) {
    return 'Signature captured. Vizor is still preparing local proofs ($ready/$total). Keep this screen open.';
  }

  @override
  String get migrationKeystoneProofsPreparing => 'Preparing local proofs';

  @override
  String get migrationKeystoneProofsPreparingEllipsis =>
      'Preparing local proofs...';

  @override
  String migrationKeystoneProofsProgress(String ready, String total) {
    return 'Preparing local proofs $ready/$total';
  }

  @override
  String get migrationKeystoneQrBodyCombined =>
      'Scan this request with Keystone to sign the preparation transactions and migration batches together.';

  @override
  String get migrationKeystoneQrBodyRound =>
      'Scan this request QR with Keystone. Keystone will show a new signed QR when it finishes.';

  @override
  String get migrationKeystoneRequestCancelled =>
      'This signing request was cancelled. Prepare it again.';

  @override
  String get migrationKeystoneRequestExpired =>
      'This Keystone signing request expired. Prepare it again.';

  @override
  String get migrationKeystoneRequestQr => 'Request QR';

  @override
  String migrationKeystoneRound(String current, String total) {
    return 'Round $current of $total';
  }

  @override
  String migrationKeystoneRoundCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count QR signing rounds',
      one: '1 QR signing round',
    );
    return '$_temp0';
  }

  @override
  String get migrationKeystoneScanIssuesBody =>
      'There may be a newer version of Keystone Cypherpunk firmware available. Check if you have the latest version.';

  @override
  String get migrationKeystoneScanIssuesConfirm => 'Ok, I will check';

  @override
  String get migrationKeystoneScanIssuesTitle =>
      'Having issues with scanning the QR code?';

  @override
  String get migrationKeystoneScanNewQr =>
      'Scan the new signed QR shown on Keystone.';

  @override
  String get migrationKeystoneScanRequest => 'Scan request with Keystone';

  @override
  String get migrationKeystoneScanSignature => 'Scan Keystone signature';

  @override
  String migrationKeystoneSignsAll(String transactions) {
    return 'Signs $transactions';
  }

  @override
  String migrationKeystoneSignsSome(String count, String transactions) {
    return 'Signs $count of $transactions';
  }

  @override
  String get migrationKeystoneToolbarReview => 'Review migration';

  @override
  String get migrationKeystoneToolbarStatus => 'Migration status';

  @override
  String migrationKeystoneTransactionTotal(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count transactions total',
      one: '1 transaction total',
    );
    return '$_temp0';
  }

  @override
  String migrationKeystoneTransactions(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count transactions',
      one: '1 transaction',
    );
    return '$_temp0';
  }

  @override
  String get migrationKeystoneTryAfterSync => 'Try again after sync finishes.';

  @override
  String get migrationKeystoneUnavailableTitle =>
      'Keystone signing unavailable';

  @override
  String get migrationKeystoneUnlockFirst =>
      'Unlock Vizor before signing migration.';

  @override
  String get migrationKeystoneWaitingForProofsLong =>
      'Signature captured. Vizor will continue when local proofs are ready.';

  @override
  String get migrationKeystoneWaitingForProofsShort =>
      'Signature captured. Waiting for local proofs.';

  @override
  String get migrationKeystoneWrongRound =>
      'This signed QR is from another round. Go back, scan the current request with Keystone, then scan its new signed QR.';

  @override
  String migrationLeftToTransfer(String amount) {
    return 'Left to transfer: $amount';
  }

  @override
  String get migrationManageCancelling => 'Cancelling...';

  @override
  String get migrationManageCannotCancel =>
      'This migration can no longer be cancelled.';

  @override
  String get migrationManageConfirm => 'Confirm';

  @override
  String get migrationManageImmediateBullet1 =>
      'Remaining split notes will be processed as an immediate migration, slightly increasing traceability';

  @override
  String get migrationManageImmediateBullet2 =>
      'Transactions already broadcast will not be reverted';

  @override
  String get migrationManageImmediateBullet3 =>
      'There’s no way to revert an immediate migration';

  @override
  String get migrationManageImmediateIntro =>
      'Process the remaining migration immediately.';

  @override
  String get migrationManageNoBalance =>
      'There is no remaining Orchard balance to migrate.';

  @override
  String get migrationManageStop => 'Stop Migration';

  @override
  String get migrationManageStopBody =>
      'This cancels the remaining scheduled migration transactions. You can re-start the migration from the home page.';

  @override
  String get migrationManageStopTitle => 'Are you sure you want to stop?';

  @override
  String get migrationManageStopping => 'Stopping...';

  @override
  String get migrationManageSwitchImmediate => 'Switch to Immediate';

  @override
  String get migrationManageTitle => 'Manage Migration';

  @override
  String get migrationManageUpdateFailed =>
      'The migration could not be updated. Please try again.';

  @override
  String get migrationMobileActionAllTransactions => 'All transactions';

  @override
  String migrationMobileActionBatch(int number) {
    return 'Batch #$number';
  }

  @override
  String get migrationMobileActionInProgress => 'Migration action in progress';

  @override
  String get migrationMobileActionNeedSignature =>
      'Transactions needing signature';

  @override
  String migrationMobileActionPrepareBatch(int number) {
    return 'Prepare batch #$number';
  }

  @override
  String migrationMobileActionPreparingBatch(int number) {
    return 'Preparing batch #$number...';
  }

  @override
  String get migrationMobileActionResign => 'Re-sign migration transactions';

  @override
  String get migrationMobileActionSign => 'Sign migration transactions';

  @override
  String migrationMobileActionSignBatch(int number) {
    return 'Sign batch #$number';
  }

  @override
  String get migrationMobileActionSubmitScheduled =>
      'Submit scheduled transaction';

  @override
  String get migrationMobileActionSubmittingScheduled =>
      'Submitting scheduled transaction...';

  @override
  String get migrationMobileAttentionContinueTitle => 'Continue your migration';

  @override
  String get migrationMobileAttentionLateTitle =>
      'A migration transaction needs attention';

  @override
  String get migrationMobileAttentionLater => 'I’ll visit later';

  @override
  String get migrationMobileAttentionOpen => 'Go to migration page';

  @override
  String get migrationMobileAttentionProofTitle =>
      'Your next migration batch is ready';

  @override
  String migrationMobileAttentionSignatureSheet(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes are ready for your signature',
      one: '1 note is ready for your signature',
    );
    return '$_temp0';
  }

  @override
  String get migrationMobileBackToHome => 'Back to home';

  @override
  String get migrationMobileBannerLate => 'Migration needs attention';

  @override
  String get migrationMobileBannerProof => 'Next migration batch is ready';

  @override
  String migrationMobileBannerRemaining(String amount) {
    return '$amount ZEC still migrating';
  }

  @override
  String migrationMobileBannerSignature(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes are ready for signing',
      one: '1 note is ready for signing',
    );
    return '$_temp0';
  }

  @override
  String migrationMobileBatchProgress(int completed, int total) {
    return '$completed/$total Batch';
  }

  @override
  String get migrationMobileCompleteBody =>
      'Migration completed successfully and you can spend your funds as usual.';

  @override
  String migrationMobileCompleteHeading(String amount) {
    return 'Your\n$amount\nare on Ironwood!';
  }

  @override
  String get migrationMobileCompleteTitle => 'You’re all set!';

  @override
  String get migrationMobileContinueThisError =>
      'Couldn\'t continue this migration. Try again.';

  @override
  String get migrationMobileCredentialsRestore =>
      'Your migration credentials need to be restored before continuing.';

  @override
  String get migrationMobileFastPrivacyConsiderPrivate =>
      'Consider choosing a Private Migration option.';

  @override
  String get migrationMobileFastPrivacyLedger =>
      'Private migration is not available for Ledger accounts.';

  @override
  String migrationMobileFastSubmittedBody(String amount) {
    return '$amount is on its way to Ironwood.';
  }

  @override
  String get migrationMobileFastSubmittedTitle => 'Migration submitted';

  @override
  String get migrationMobileFastTitle => 'Fast Migration';

  @override
  String get migrationMobileHowItWorksNavTitle => 'About';

  @override
  String migrationMobileIntroBody(String amount) {
    return 'Your $amount ZEC is currently in Orchard. To keep using these funds for shielded payments, you\'ll need to move them to Ironwood. You\'ll review the migration plan before any funds move.';
  }

  @override
  String get migrationMobileIntroReleaseNote => 'Official release note';

  @override
  String get migrationMobileIntroTitle => 'Zcash Network Update';

  @override
  String get migrationMobileKeystoneConfirmPrepSemantics =>
      'Confirm migration preparation with Keystone';

  @override
  String get migrationMobileKeystoneConfirmTransferSemantics =>
      'Confirm migration transfer with Keystone';

  @override
  String get migrationMobileKeystoneHelpPrompt =>
      'Tap QR on your Keystone,\nthen scan this QR code.';

  @override
  String get migrationMobileKeystoneHelpSemantics =>
      'Keystone QR scanning help';

  @override
  String get migrationMobileKeystoneLoadingQrSemantics => 'Loading QR code';

  @override
  String get migrationMobileKeystoneReconnect =>
      'Reconnect or re-import your Keystone account to continue this migration.';

  @override
  String get migrationMobileKeystoneRequestQrSemantics =>
      'Keystone request QR code';

  @override
  String get migrationMobileKeystoneRequiredStatus =>
      'Keystone account required';

  @override
  String get migrationMobileKeystoneResignMessage =>
      'Sign the rebuilt migration transactions with Keystone to continue.';

  @override
  String get migrationMobileKeystoneScanCaption =>
      'Scan the QR code on your\nKeystone to confirm';

  @override
  String get migrationMobileKeystoneScanPrepSemantics =>
      'Scan the signed migration preparation from Keystone';

  @override
  String get migrationMobileKeystoneScanProgress => 'Scan progress';

  @override
  String get migrationMobileKeystoneScanTransferSemantics =>
      'Scan the signed migration transfer from Keystone';

  @override
  String get migrationMobileManageCheckError =>
      'Couldn\'t check the migration status. Please try again.';

  @override
  String get migrationMobileManageChecking => 'Checking migration status...';

  @override
  String get migrationMobileManageNoRevert =>
      'Transactions already broadcast will not be reverted.';

  @override
  String get migrationMobileManageRetryStatus => 'Retry status check';

  @override
  String get migrationMobileManageStopAction => 'Stop migration';

  @override
  String get migrationMobileManageStopBody =>
      'Stop the remaining migration. Funds already migrated will stay in Ironwood.';

  @override
  String get migrationMobileManageStopTitle => 'Stop migration?';

  @override
  String get migrationMobileManageSwitchAction => 'Switch to Fast';

  @override
  String get migrationMobileManageSwitchBody =>
      'Stop the private schedule and review a Fast migration for your remaining balance. Fast migration increases traceability and cannot be reversed once submitted.';

  @override
  String get migrationMobileManageSwitchTitle => 'Switch to Fast?';

  @override
  String get migrationMobileManageTitle => 'Manage migration';

  @override
  String get migrationMobileManageUnavailable =>
      'This migration is no longer available to manage.';

  @override
  String get migrationMobileManageWaitingBroadcast =>
      'Waiting for any active broadcast to finish before stopping the remaining migration.';

  @override
  String get migrationMobileNextConfirmationsArriving =>
      'Confirmations are still arriving.\nYou can leave Vizor and check again later.';

  @override
  String migrationMobileNextExpectedIn(String timing) {
    return 'Next migration step expected in\n$timing.';
  }

  @override
  String migrationMobileNextNotificationsOffBlock(int height, String timing) {
    return 'Notifications are disabled. Open Vizor after block $height ($timing) and approve the next migration batch.';
  }

  @override
  String get migrationMobileNextNotificationsOffNoTiming =>
      'Notifications are disabled. Open Vizor again when the timing is available and approve the next migration batch.';

  @override
  String get migrationMobileNextNotificationsOffOpen =>
      'Notifications are disabled. Open Vizor again to continue.';

  @override
  String get migrationMobileNextNotificationsOnLeave =>
      'Notifications are on. You can leave Vizor and check back later.';

  @override
  String get migrationMobileNextOnTheWay =>
      'Next migration step is on the way.';

  @override
  String get migrationMobileNextReadyAuto =>
      'The scheduled transaction is ready for automatic submission. Keep Vizor open.';

  @override
  String get migrationMobileNextStepReady =>
      'The next migration step is ready. Keep Vizor open to continue.';

  @override
  String migrationMobileNextTimingUntil(String timing) {
    return 'Time until the next migration step: $timing.\nNotifications are on; you can leave Vizor and check back later.';
  }

  @override
  String get migrationMobileNextTorDisclosure =>
      'While Vizor is closed, migration continues over a direct connection.';

  @override
  String get migrationMobileNotifyAllow => 'Allow notifications';

  @override
  String get migrationMobileNotifyBody =>
      'Some migration steps require approval. We’ll notify you when it’s time, so you can respond quickly and avoid unnecessary delays.';

  @override
  String get migrationMobileNotifyConfirmBody =>
      'Without notifications, you’ll need to remember to open Vizor regularly and approve the next migration step when it’s ready.';

  @override
  String get migrationMobileNotifyConfirmNote =>
      'Otherwise, your migration may take longer.';

  @override
  String get migrationMobileNotifyConfirmTitle =>
      'Continue without notifications?';

  @override
  String get migrationMobileNotifyContinueWithout =>
      'Continue without notifications';

  @override
  String get migrationMobileNotifyHeading => 'Keep your migration on schedule';

  @override
  String get migrationMobileNotifyStillOff =>
      'Notifications are still off. Allow them from Settings, or continue without notifications.';

  @override
  String get migrationMobileNotifyTitle => 'Enable notifications';

  @override
  String migrationMobileOptionImmediateBody(String estimate) {
    return 'Fast ($estimate per transaction) but less private. You may need to approve several transactions.';
  }

  @override
  String get migrationMobileOptionPrivateBody =>
      'Splits transactions into multiple parts to minimize traceability but will take several hours to days.';

  @override
  String get migrationMobileOptionPrivateUnavailableAndroid =>
      'Not available on Android.';

  @override
  String get migrationMobileOptionsNavTitle => 'How to Migrate';

  @override
  String get migrationMobileOptionsOpenError =>
      'Couldn\'t open migration preparation. Try again.';

  @override
  String get migrationMobileOptionsSubtitleAndroid =>
      'Private migration is temporarily unavailable on Android. Choose Immediate to continue.';

  @override
  String migrationMobileOptionsSubtitleAndroidRest(String amount) {
    return '$amount ZEC is still in Orchard. Private migration is temporarily unavailable on Android. Choose Immediate to continue.';
  }

  @override
  String get migrationMobileOptionsSubtitleLedger =>
      'Private migration is not available for Ledger accounts. Choose Immediate to continue.';

  @override
  String migrationMobileOptionsSubtitleLedgerRest(String amount) {
    return '$amount ZEC is still in Orchard. Private migration is not available for Ledger accounts. Choose Immediate to continue.';
  }

  @override
  String get migrationMobileOptionsSubtitleVault =>
      'Private migration is not available for Vizor Vault accounts. Choose Immediate to continue.';

  @override
  String migrationMobileOptionsSubtitleVaultRest(String amount) {
    return '$amount ZEC is still in Orchard. Private migration is not available for Vizor Vault accounts. Choose Immediate to continue.';
  }

  @override
  String get migrationMobileOptionsTitle => 'Choose How to Migrate';

  @override
  String get migrationMobileOptionsTitleRest => 'How to Move the Rest';

  @override
  String get migrationMobilePrepAdvancing =>
      'Preparing the next transactions. Keep Vizor open.';

  @override
  String get migrationMobilePrepBackgroundTracking =>
      'Confirming in the background. You can close Vizor.';

  @override
  String get migrationMobilePrepBackgroundUnsupported =>
      'This device can’t confirm in the background. Keep Vizor open.';

  @override
  String get migrationMobilePrepContinue => 'Continue preparation';

  @override
  String get migrationMobilePrepContinueKeystone => 'Continue with Keystone';

  @override
  String get migrationMobilePrepDoneBody =>
      'Preparation is complete. Check your migration status for progress and any action needed.';

  @override
  String get migrationMobilePrepDoneTitle => 'Preparation is done';

  @override
  String get migrationMobilePrepDuration => 'Preparation will\ntake 10–20 min';

  @override
  String get migrationMobilePrepInfoThenBegin =>
      'Once preparation finishes, your migration can begin.';

  @override
  String get migrationMobilePrepKeystoneSignature =>
      'Preparation needs another Keystone signature.';

  @override
  String get migrationMobilePrepNotificationsDisabled =>
      'Allow notifications to continue in the background, or keep Vizor open.';

  @override
  String get migrationMobilePrepPausedLeft =>
      'Preparation was paused because you left.';

  @override
  String get migrationMobilePrepSyncingWallet => 'Syncing your wallet…';

  @override
  String get migrationMobilePreparingTitle => 'Preparing your migration';

  @override
  String get migrationMobileProcessChooseBody =>
      'Compare a privacy-optimized schedule with a faster migration.';

  @override
  String get migrationMobileProcessChooseTitle => 'Choose how you migrate';

  @override
  String get migrationMobileProcessMoveBody =>
      'Privacy-optimized migrations send parts at staggered times to reduce linkability.';

  @override
  String get migrationMobileProcessMoveTitle => 'Move to Ironwood';

  @override
  String get migrationMobileProcessPrepareBody =>
      'Vizor reorganizes your balance into common-sized parts before migration begins.';

  @override
  String get migrationMobileProcessPrepareTitle => 'Prepare your balance';

  @override
  String get migrationMobileProcessSpendBody =>
      'Each confirmed Ironwood amount is available to spend while the rest continues.';

  @override
  String get migrationMobileProcessSpendTitle => 'Spend as funds arrive';

  @override
  String get migrationMobileProgressAllClear =>
      'All clear. Migration is in progress';

  @override
  String migrationMobileProgressAllClearBatch(int number) {
    return 'All clear. Processing batch #$number';
  }

  @override
  String migrationMobileProgressBatchReady(int number) {
    return 'Batch #$number is ready.';
  }

  @override
  String get migrationMobileProgressNextStep =>
      'Waiting for next migration step';

  @override
  String get migrationMobileProgressReadyNow => 'Ready now';

  @override
  String get migrationMobileProgressScheduledReady =>
      'Scheduled transaction ready';

  @override
  String get migrationMobileProgressSyncingBody =>
      'Checking the latest confirmations and migration status.';

  @override
  String get migrationMobileProgressSyncingTitle =>
      'Syncing migration progress';

  @override
  String get migrationMobileProgressWaitingWindowBody =>
      'Preparation is complete, but we are waiting\nfor the next available signing window.\nWe’ll let you know when it’s time to take action.';

  @override
  String get migrationMobileProgressYourConfirmation =>
      'Waiting for your confirmation';

  @override
  String get migrationMobileRebuildAction => 'Rebuild';

  @override
  String get migrationMobileRebuildBody =>
      'Vizor will first check that the pending transactions were not sent. It will then rebuild the migration for only your remaining balance. Any confirmed transfers will stay unchanged.';

  @override
  String get migrationMobileRebuildTitle => 'Rebuild migration?';

  @override
  String get migrationMobileRecover => 'Recover';

  @override
  String get migrationMobileRecovering => 'Recovering...';

  @override
  String get migrationMobileResuming => 'Resuming...';

  @override
  String get migrationMobileScheduleChange => 'Change';

  @override
  String migrationMobileScheduleConfirming(int count, int target) {
    return 'Confirming $count/$target';
  }

  @override
  String get migrationMobileScheduleDuration => 'Duration';

  @override
  String get migrationMobileScheduleLoading => 'Loading migration schedule';

  @override
  String get migrationMobileScheduleMigrating => 'Migrating…';

  @override
  String get migrationMobileScheduleMigrationNote => 'Migration note';

  @override
  String get migrationMobileScheduleNextRound => 'Next round';

  @override
  String migrationMobileScheduleOf(int current, int total) {
    return '$current of $total';
  }

  @override
  String get migrationMobileScheduleOverdue => 'Overdue';

  @override
  String get migrationMobileSchedulePreparationProgress =>
      'Preparation progress';

  @override
  String get migrationMobileScheduleReadyIn => 'Ready in';

  @override
  String get migrationMobileScheduleReturn => 'Return';

  @override
  String migrationMobileScheduleRound(int round) {
    return 'Round $round';
  }

  @override
  String get migrationMobileScheduleRoundsRemaining => 'Rounds remaining';

  @override
  String get migrationMobileScheduleSpendable => 'Ironwood spendable';

  @override
  String migrationMobileScheduleSplitRound(int round) {
    return 'Split round $round';
  }

  @override
  String get migrationMobileScheduleUnavailableBody =>
      'Vizor couldn\'t load the latest schedule. Your saved migration state is unchanged.';

  @override
  String get migrationMobileStartErrorFallback =>
      'Try again when you are ready.';

  @override
  String get migrationMobileStartErrorTitle =>
      'Couldn\'t prepare your migration';

  @override
  String get migrationMobileStartLoadingBody =>
      'Vizor is preparing your migration. This may take a moment.';

  @override
  String get migrationMobileStartMessageOrganizing =>
      'Organizing migration batches...';

  @override
  String get migrationMobileStartMessagePreparing =>
      'Preparing your migration...';

  @override
  String get migrationMobileStartReadyBody =>
      'Continue to sign the preparation transactions and migration batches together with Keystone.';

  @override
  String get migrationMobileSyncingProgress =>
      'Syncing the migration progress.';

  @override
  String get migrationMobileTimingUpdating => 'calculating';

  @override
  String get migrationMobileViewSchedule => 'View schedule';

  @override
  String get migrationMobileWaitLoopCaption =>
      'Repeat several times,\nwaiting could take 2–10\nhours';

  @override
  String get migrationMobileWaitLoopSign => 'Sign';

  @override
  String migrationMobileWaitLoopSignLine(String highlight) {
    return '$highlight the batch of transactions';
  }

  @override
  String get migrationMobileWaitLoopWait => 'Wait';

  @override
  String migrationMobileWaitLoopWaitLine(String highlight) {
    return '$highlight for the window';
  }

  @override
  String get migrationNextActionDetailAllNotesCompleted =>
      'All notes completed';

  @override
  String get migrationNextActionDetailAt => 'at';

  @override
  String get migrationNextActionDetailExpectedAt => 'Expected at';

  @override
  String get migrationNextActionDetailPreparing => 'Preparing migration';

  @override
  String get migrationNextActionDetailReadyToSign => 'Ready to sign';

  @override
  String get migrationNextActionDetailSendingNow => 'Sending now';

  @override
  String get migrationNextActionDetailWaitingForConfirmations =>
      'Waiting for confirmations';

  @override
  String get migrationNextActionLabelAwaitingMining => 'Awaiting mining';

  @override
  String get migrationNextActionLabelComplete => 'Migration complete';

  @override
  String get migrationNextActionLabelFinalizing => 'Finalizing migration';

  @override
  String get migrationNextActionLabelNext => 'Next migration';

  @override
  String get migrationNextActionLabelNextWindow => 'Next migration window';

  @override
  String get migrationNextActionLabelOpeningWindow =>
      'Opening migration window';

  @override
  String get migrationNextActionLabelSending => 'Sending migration';

  @override
  String get migrationNextActionLabelWindowReady => 'Migration window ready';

  @override
  String get migrationNotScheduled => 'Not scheduled';

  @override
  String migrationNotesAwaitingConfirmation(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes awaiting confirmation',
      one: '1 note awaiting confirmation',
    );
    return '$_temp0';
  }

  @override
  String migrationNotesBroadcast(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes broadcast',
      one: '1 note broadcast',
    );
    return '$_temp0';
  }

  @override
  String migrationNotesRemaining(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes remaining',
      one: '1 note remaining',
    );
    return '$_temp0';
  }

  @override
  String get migrationOptionImmediate => 'Immediate';

  @override
  String get migrationOptionImmediateBody =>
      'Fast but less private. You may need to approve more than one transaction.';

  @override
  String get migrationOptionPrivate => 'Private';

  @override
  String get migrationOptionPrivateBody =>
      'Splits transactions into multiple parts to minimize traceability, but will take longer.';

  @override
  String get migrationOptionPrivateLedger =>
      'Not available for Ledger accounts.';

  @override
  String get migrationOptionPrivateVault =>
      'Not available for Vizor Vault accounts.';

  @override
  String get migrationOptionRecommended => 'Recommended';

  @override
  String get migrationOptionsBody =>
      'Choose between more privacy over time or a faster migration. You can review the details before anything moves.';

  @override
  String migrationOptionsBodyMoveRest(String amount) {
    return '$amount ZEC is still in Orchard. Choose between more privacy over time or a faster migration.';
  }

  @override
  String get migrationOptionsSelectReview => 'Select & review';

  @override
  String get migrationOptionsTitle => 'Choose how to migrate';

  @override
  String get migrationOptionsTitleMoveRest => 'How to move the rest';

  @override
  String migrationOverallProgress(String completed, String total) {
    return '$completed of $total complete';
  }

  @override
  String migrationPlannedBatches(String count) {
    return '$count Planned batches';
  }

  @override
  String get migrationPoolIronwood => 'Ironwood Pool';

  @override
  String get migrationPoolLegacy => '(Legacy)';

  @override
  String get migrationPoolOrchard => 'Orchard Pool';

  @override
  String get migrationPoolSapling => 'Sapling Pool';

  @override
  String migrationPreparationConfirmations(String confirmed, String target) {
    return '$confirmed of $target confirmations';
  }

  @override
  String migrationPreparationSplitProgress(String current, String total) {
    return 'Preparing split $current of $total';
  }

  @override
  String migrationPreparationSplitStep(String current, String total) {
    return 'Split $current of $total';
  }

  @override
  String get migrationPreparationSplitTransactions =>
      'Preparing split transactions';

  @override
  String get migrationPreparationTipDelay =>
      'Once preparation finishes, your migration will begin automatically after a long intentional delay.';

  @override
  String get migrationPreparationTipOrganizing =>
      'We’re organizing your balance into common-sized parts. This makes your migration harder to link.';

  @override
  String get migrationPreparationTipRounds =>
      'We may have to do multiple rounds of note splitting depending on your balance.';

  @override
  String get migrationPreparingBatch => 'Preparing batch...';

  @override
  String get migrationPrivacyLockDescription =>
      'We auto-locked Vizor after 10 minutes of inactivity.';

  @override
  String migrationProgressTipBlockTime(String seconds) {
    return 'Each Zcash block takes about $seconds seconds to create, but timing can vary with network conditions.';
  }

  @override
  String get migrationProgressTipClose =>
      'You can close Vizor anytime. Migration will pause, and you can resume it when you return.';

  @override
  String get migrationProgressTipKeepRunning =>
      'Keep Vizor running and the migration will automatically run in the background.';

  @override
  String get migrationReadyNow => 'ready now';

  @override
  String get migrationRetryMigration => 'Retry migration';

  @override
  String get migrationRetrying => 'Retrying...';

  @override
  String get migrationReviewAmountToMigrate => 'Amount to migrate';

  @override
  String get migrationReviewAnalyzeErrorTitle =>
      'Couldn\'t analyze this balance';

  @override
  String get migrationReviewCompleteIn => 'Migration complete in';

  @override
  String get migrationReviewKeepRunningBody =>
      'Preparation continues while the app is minimized, then migration starts automatically.';

  @override
  String get migrationReviewKeepRunningTitle => 'Keep Vizor running';

  @override
  String get migrationReviewStart => 'Start migration';

  @override
  String get migrationReviewStarting => 'Starting…';

  @override
  String get migrationRingAllSplitsCompleted => 'All splits completed';

  @override
  String get migrationRingConfirmingSplit => 'Confirming split';

  @override
  String get migrationRingNextSplit => 'Next split';

  @override
  String get migrationRingPreparationComplete => 'Preparation complete';

  @override
  String get migrationRingPreparingSchedule => 'Preparing schedule';

  @override
  String get migrationRingScheduled => 'Scheduled';

  @override
  String get migrationRingSplitInProgress => 'Split in progress';

  @override
  String get migrationRingStatusCompleted => 'completed';

  @override
  String get migrationRingStatusConfirming => 'confirming';

  @override
  String get migrationRingStatusMigrating => 'migrating';

  @override
  String get migrationRingStatusNeedsInput => 'needs input';

  @override
  String get migrationRingStatusNotStarted => 'not started';

  @override
  String get migrationRingStatusPreparing => 'preparing';

  @override
  String get migrationRingStatusScheduled => 'scheduled';

  @override
  String get migrationRingWaitingForBlock => 'Waiting for block';

  @override
  String get migrationRingWaitingForPreviousSplit =>
      'Waiting for previous split';

  @override
  String get migrationRouteNotAvailable =>
      'Migration is not available for this account.';

  @override
  String get migrationRouteNotNeeded =>
      'Migration is not needed for this account.';

  @override
  String get migrationRouteStatusFailed => 'Couldn\'t verify migration status.';

  @override
  String get migrationRouteSyncFailed =>
      'Sync could not finish. Try again once Vizor is synced.';

  @override
  String get migrationScheduleBroadcasting => 'Broadcasting';

  @override
  String get migrationScheduleCalculating => 'Calculating';

  @override
  String migrationScheduleCompletedAtBlock(String height) {
    return 'Completed at block $height';
  }

  @override
  String migrationScheduleConfirmingProgress(String count, String target) {
    return 'Confirming $count/$target';
  }

  @override
  String get migrationScheduleCurrentRound => 'Current round';

  @override
  String migrationScheduleExpected(String height) {
    return 'Expected #$height';
  }

  @override
  String get migrationScheduleOutputChange => 'Stays in Orchard';

  @override
  String migrationScheduleOutputContinuation(String round) {
    return 'Used in round $round';
  }

  @override
  String get migrationScheduleOutputMigration => 'For migration';

  @override
  String get migrationSchedulePending => 'Schedule pending';

  @override
  String get migrationScheduleReadyToMigrate => 'Ready to migrate';

  @override
  String get migrationScheduleRecalculating => 'Recalculating';

  @override
  String migrationScheduleRescheduled(String height) {
    return 'Rescheduled #$height';
  }

  @override
  String migrationScheduleRoundProgress(String current, String total) {
    return '$current of $total';
  }

  @override
  String migrationScheduleScheduledAt(String height) {
    return 'Scheduled #$height';
  }

  @override
  String migrationScheduleSemanticsAwaiting(String height) {
    return 'waiting for previous split, expected at block $height';
  }

  @override
  String migrationScheduleSemanticsBroadcast(String height) {
    return 'broadcast, waiting to be mined, projected completion at block $height';
  }

  @override
  String migrationScheduleSemanticsCompletedAt(String height) {
    return 'completed at block $height';
  }

  @override
  String get migrationScheduleSemanticsDue => 'due now';

  @override
  String get migrationScheduleSemanticsMigrating =>
      'broadcast, waiting to be mined';

  @override
  String migrationScheduleSemanticsNote(
    String number,
    String amount,
    String state,
  ) {
    return 'Note $number, $amount ZEC, $state.';
  }

  @override
  String migrationScheduleSemanticsNoteConfirming(String count, String target) {
    return 'confirming, $count of $target confirmations';
  }

  @override
  String migrationScheduleSemanticsNoteConfirmingMined(
    String count,
    String target,
    String height,
  ) {
    return 'confirming, $count of $target confirmations, mined at block $height';
  }

  @override
  String migrationScheduleSemanticsOutput(String amount, String destination) {
    return '$amount ZEC, $destination';
  }

  @override
  String get migrationScheduleSemanticsOutputChange => 'stays in Orchard';

  @override
  String migrationScheduleSemanticsOutputContinuation(String round) {
    return 'used in round $round';
  }

  @override
  String get migrationScheduleSemanticsOutputMigration => 'for migration';

  @override
  String migrationScheduleSemanticsOutputs(String outputs) {
    return 'Outputs: $outputs.';
  }

  @override
  String get migrationScheduleSemanticsPending => 'schedule pending';

  @override
  String get migrationScheduleSemanticsReadyToSign => 'ready to sign';

  @override
  String migrationScheduleSemanticsRescheduled(String from, String to) {
    return 'rescheduled from block $from to block $to';
  }

  @override
  String migrationScheduleSemanticsScheduled(String height) {
    return 'scheduled at block $height';
  }

  @override
  String migrationScheduleSemanticsSplit(
    String number,
    String amount,
    String state,
  ) {
    return 'Split $number, $amount ZEC, $state.';
  }

  @override
  String migrationScheduleSemanticsSplitConfirming(
    String count,
    String target,
    String height,
  ) {
    return 'confirming, $count of $target confirmations, projected completion at block $height';
  }

  @override
  String migrationScheduleSemanticsWaitingWindow(String height) {
    return 'waiting for window at block $height';
  }

  @override
  String migrationScheduleSplitRound(String number) {
    return 'Split round $number';
  }

  @override
  String get migrationScheduleTitle => 'Migration Schedule';

  @override
  String get migrationScheduleTitlePreparation => 'Preparation Schedule';

  @override
  String get migrationScheduleUnavailableBody =>
      'Vizor couldn\'t load the latest migration schedule. Your saved migration state is unchanged.';

  @override
  String get migrationScheduleUnavailableTitle =>
      'Migration schedule unavailable';

  @override
  String get migrationScheduleWaitingToBeMined => 'Waiting to be mined';

  @override
  String migrationScheduleWindow(String height) {
    return 'Window #$height';
  }

  @override
  String migrationSemanticsNote(String number, String amount, String status) {
    return 'Note $number: $amount ZEC, $status.';
  }

  @override
  String get migrationSemanticsNotesOrder =>
      'Migration notes in expected processing order.';

  @override
  String get migrationSemanticsPreparingNotes => 'Preparing migration notes.';

  @override
  String migrationSignBatch(String number) {
    return 'Sign Batch #$number';
  }

  @override
  String get migrationSignWithKeystone => 'Sign with Keystone';

  @override
  String get migrationStageFinish => 'Finish';

  @override
  String get migrationStageMigration => 'Migration';

  @override
  String get migrationStagePreparation => 'Preparation';

  @override
  String get migrationStatusAttentionBody =>
      'Vizor hit a recoverable migration error before completing the Ironwood transition.';

  @override
  String get migrationStatusAttentionFooter =>
      'No funds are lost. Retry migration after checking that Vizor is synced and online.';

  @override
  String get migrationStatusAttentionTitle => 'Migration Needs Attention';

  @override
  String get migrationStatusBroadcasted => 'Broadcasted';

  @override
  String get migrationStatusBroadcastingBody =>
      'Vizor is broadcasting the prepared Ironwood migration transaction.';

  @override
  String get migrationStatusCompleteBody =>
      'Your funds have moved into the Ironwood pool.';

  @override
  String get migrationStatusCompleteFooter =>
      'You can return home and continue using Vizor.';

  @override
  String get migrationStatusCompleteTitle => 'Migration Complete';

  @override
  String get migrationStatusConfirmingBody =>
      'The migration transaction was broadcast. Vizor is waiting for network confirmations.';

  @override
  String get migrationStatusDefaultBody =>
      'Vizor is tracking the current Ironwood migration state.';

  @override
  String get migrationStatusDefaultButton => 'Migration in progress';

  @override
  String get migrationStatusDefaultFooter =>
      'This state is visible for diagnostics while the migration flow is being connected.';

  @override
  String get migrationStatusDefaultTitle => 'Migration Status';

  @override
  String get migrationStatusLeaveFooter =>
      'You can leave this screen.\nBut keep Vizor open & running.';

  @override
  String get migrationStatusLedgerUnsupported =>
      'Ledger private migration is not supported because this flow requires batched signing.';

  @override
  String get migrationStatusPausedBody =>
      'The private migration is paused before the next action.';

  @override
  String get migrationStatusPausedButton => 'Paused';

  @override
  String get migrationStatusPausedFooter =>
      'No new transaction will be prepared until migration execution is resumed.';

  @override
  String get migrationStatusPausedTitle => 'Migration Paused';

  @override
  String get migrationStatusPendingBroadcasts => 'Pending broadcasts';

  @override
  String get migrationStatusPreparingBody =>
      'This usually takes around 30 minutes per split.';

  @override
  String get migrationStatusReadyBody =>
      'The private split is ready. The next step will prepare the Ironwood migration batch.';

  @override
  String get migrationStatusReadyFooter =>
      'Continue migration to prepare and broadcast the Ironwood transaction when it is due.';

  @override
  String get migrationStatusReadyTitle => 'Ready to Migrate';

  @override
  String get migrationStatusScheduledBody =>
      'Your migration transaction is prepared and waiting for its scheduled broadcast window.';

  @override
  String get migrationStatusScheduledFooter =>
      'When Vizor is open, scheduled broadcasts will be advanced by the migration worker.';

  @override
  String get migrationStatusScheduledTitle => 'Broadcast Scheduled';

  @override
  String get migrationStatusSplitProgress => 'Split progress';

  @override
  String get migrationStatusUnavailableBody =>
      'Vizor couldn\'t verify the current Ironwood migration state. No new migration will start until the status can be checked.';

  @override
  String get migrationStatusUnavailableHint =>
      'Return home and try again after sync refreshes. If a migration is already in progress, Vizor will continue from the saved state after it can be read.';

  @override
  String get migrationStatusUnavailableTitle => 'Migration status unavailable';

  @override
  String get migrationSummaryCurrentBlock => 'Current block';

  @override
  String get migrationSummaryEstCompletion => 'Est. completion';

  @override
  String get migrationSummaryLeftToMigrate => 'Left to migrate';

  @override
  String get migrationSummaryOverallProgress => 'Overall progress';

  @override
  String migrationTransactionOrdinal(String ordinal) {
    return 'Transaction $ordinal';
  }

  @override
  String migrationTransactionOrdinalOfTotal(String ordinal, String total) {
    return 'Transaction $ordinal of $total';
  }

  @override
  String get migrationUpgradeStopBody =>
      'Transfers signed before the upgrade can’t be sent after it. Your funds are safe.';

  @override
  String get migrationUpgradeStopMoveRemainingLabel => 'Move remaining balance';

  @override
  String get migrationUpgradeStopMovedLabel => 'Moved to Ironwood';

  @override
  String get migrationUpgradeStopRemainingLabel => 'Still in Orchard';

  @override
  String get migrationUpgradeStopRingMessage =>
      'Stopped by the\nnetwork upgrade';

  @override
  String get migrationViewSchedule => 'View Schedule';

  @override
  String get nativeBiometricEnableTitle => 'Enable fingerprint unlock';

  @override
  String get nativeBiometricUsePasscode => 'Use passcode';

  @override
  String get nativeIronwoodContinueBody =>
      'Open Vizor to prepare the next migration transfer.';

  @override
  String get nativeIronwoodContinueTitle => 'Continue your Ironwood migration';

  @override
  String get nativeIronwoodNeedsAttentionBody =>
      'Open Vizor to review and continue your migration.';

  @override
  String get nativeIronwoodNeedsAttentionTitle =>
      'Ironwood migration needs attention';

  @override
  String get nativeLedgerApduArgumentsInvalid =>
      'Ledger APDU arguments are invalid.';

  @override
  String get nativeLedgerApduListInvalid =>
      'Ledger signing APDU list is empty or invalid.';

  @override
  String get nativeLedgerAppSwitchTimedOut =>
      'Vizor could not resume after opening the Zcash app. Try again.';

  @override
  String get nativeLedgerBleUnsupported =>
      'This device does not support Bluetooth LE.';

  @override
  String get nativeLedgerBleUnsupportedAndroid =>
      'This Android device does not support Bluetooth LE.';

  @override
  String get nativeLedgerBluetoothUnavailable => 'Bluetooth is unavailable.';

  @override
  String get nativeLedgerCommunicationFailed =>
      'Could not communicate with Ledger. Try again.';

  @override
  String get nativeLedgerDiscoveryFailed =>
      'Could not discover Ledger devices. Try again.';

  @override
  String get nativeLedgerInvalidResponse =>
      'Ledger returned an invalid response.';

  @override
  String nativeLedgerOperationFailed(String reason) {
    return 'Ledger operation failed: $reason';
  }

  @override
  String get nativeLedgerPermissionRequestActive =>
      'A Ledger permission request is already active.';

  @override
  String get nativeLedgerZcashAppNotInstalled =>
      'The Zcash app is not installed on this Ledger.';

  @override
  String nativeMigrationAccountsNeedAttentionBody(String count) {
    return '$count accounts need attention. Open Vizor to continue.';
  }

  @override
  String get nativeMigrationNeedsAttentionTitle => 'Migration needs attention';

  @override
  String get nativeMigrationStoppedByUpgradeBody =>
      'Open Vizor to move the rest of your balance.';

  @override
  String get nativeMigrationStoppedByUpgradeTitle =>
      'Migration stopped by network upgrade';

  @override
  String get nativeMigrationTransfersSentBody =>
      'All scheduled transfers were submitted. Open Vizor to check the status.';

  @override
  String get nativeMigrationTransfersSentTitle => 'Migration transfers sent';

  @override
  String get nativeMigrationUpdatesTitle => 'Migration updates';

  @override
  String get nativeOpenToContinue => 'Open Vizor to continue.';

  @override
  String get nativePrepAccountsChanged => 'Your wallet accounts changed';

  @override
  String nativePrepAccountsReadyBody(String count) {
    return '$count accounts are ready for the next step. Open Vizor to continue.';
  }

  @override
  String get nativePrepCheckingConfirmations =>
      'Checking transaction confirmations';

  @override
  String get nativePrepCompleteTitle => 'Migration preparation complete';

  @override
  String get nativePrepConfirmedTitle => 'Preparation transactions confirmed';

  @override
  String get nativePrepOpenToContinueMigration =>
      'Open Vizor to continue your migration';

  @override
  String get nativePrepOpenToResume => 'Open Vizor to resume';

  @override
  String get nativePrepOpenToStartNextStep =>
      'Open Vizor to start the next step';

  @override
  String get nativePrepOpenToStartNextStepBody =>
      'Open Vizor to start the next step.';

  @override
  String nativePrepProgress(String completed, String total) {
    return '$completed of $total preparation transactions confirmed';
  }

  @override
  String get nativePrepStoppedTitle => 'Preparation stopped';

  @override
  String get nativePrepTaskTitle => 'Preparing your migration';

  @override
  String get nativePrepTrackingPausedBody =>
      'Open Vizor to resume migration preparation.';

  @override
  String get nativePrepTrackingPausedTitle => 'Preparation tracking paused';

  @override
  String get nativePrepUpdatesTitle => 'Migration preparation updates';

  @override
  String get nativeTorUpdateBody =>
      'Updating over Tor may take longer. Turning Tor off switches all Vizor network requests to a direct connection.';

  @override
  String get nativeTorUpdateCancel => 'Cancel';

  @override
  String get nativeTorUpdateClose => 'Close';

  @override
  String get nativeTorUpdateContinue => 'Continue with Tor';

  @override
  String get nativeTorUpdateDisableFailedBody =>
      'Tor remains on. Turn it off in Settings, then check for updates again.';

  @override
  String get nativeTorUpdateDisableFailedTitle => 'Couldn’t turn off Tor';

  @override
  String get nativeTorUpdateRestartFailedBody =>
      'Tor is off. Check for updates again to continue with a direct connection.';

  @override
  String get nativeTorUpdateRestartFailedTitle => 'Couldn’t restart the update';

  @override
  String get nativeTorUpdateTitle => 'Use Tor for this update?';

  @override
  String get nativeTorUpdateTurnOff => 'Turn off Tor and update';

  @override
  String get navActivity => 'Activity';

  @override
  String get navHome => 'Home';

  @override
  String get navPay => 'Pay';

  @override
  String get navSettings => 'Settings';

  @override
  String get navSignOut => 'Sign out';

  @override
  String get navSwap => 'Swap';

  @override
  String get navVote => 'Vote';

  @override
  String get nearSwapPrivacyUnsaved =>
      'Couldn\'t save this choice. It applies until you close Vizor.';

  @override
  String get networkPrivacyFinishUpdateBeforeTorOff =>
      'Finish the current software update before turning off Tor.';

  @override
  String get networkPrivacyFinishUpdateBeforeTorOn =>
      'Finish the current software update before turning on Tor.';

  @override
  String get networkPrivacyTorStartupFailed =>
      'Couldn\'t connect to Tor. Network requests are paused.';

  @override
  String get networkPrivacyTorUpdatesUnavailable =>
      'Tor is connected, but software updates are unavailable. Turn off Tor to update directly.';

  @override
  String get networkPrivacyUpdatesUnavailable =>
      'Software updates are unavailable. Other network requests still use a direct connection.';

  @override
  String get networkSettingsTitle => 'Network settings';

  @override
  String get onboardingAdd => 'Add';

  @override
  String get onboardingAddBip39PassphraseOptional =>
      'Add BIP39 Passphrase (Optional)';

  @override
  String get onboardingAddBip39PassphraseSemantics => 'Add BIP39 passphrase';

  @override
  String get onboardingAddressShieldedBodyMobile =>
      'Address starts with u1 (or zs for legacy).\nOnly you can see your account balance and transaction history.';

  @override
  String onboardingAddressShieldedDescription(
    String unifiedPrefix,
    String legacyPrefix,
  ) {
    return 'Address starts with $unifiedPrefix (or $legacyPrefix for legacy). Only you can see your account balance and transaction history.';
  }

  @override
  String get onboardingAddressShieldedTitleMobile => 'Shielded Address';

  @override
  String get onboardingAddressTransparentDescription =>
      'Address starts with t, similar to Bitcoin, your address\' balance and transaction history are publicly visible.';

  @override
  String get onboardingAddressTransparentTitleMobile => 'Transparent Address';

  @override
  String get onboardingAddressTypesSubtitle =>
      'Zcash has two address types.\nOne for privacy, one for transparency.';

  @override
  String get onboardingAddressTypesTitle => 'Zcash Address Types';

  @override
  String onboardingBiometricEnableFailed(String method) {
    return 'Couldn\'t enable $method. You can try again in settings.';
  }

  @override
  String onboardingBiometricSetUpFirst(String method) {
    return 'Set up $method in your device settings first.';
  }

  @override
  String get onboardingBiometricSubtitle =>
      'This is an easy and fast way to sign in.\nYou can switch back to passcode anytime.';

  @override
  String onboardingBiometricTitle(String method) {
    return 'Unlock your wallet\nwith $method';
  }

  @override
  String get onboardingBip39PassphraseClear => 'Clear BIP39 passphrase';

  @override
  String get onboardingBip39PassphraseExplanation =>
      'Add an optional passphrase (“25th word”) to create/import a separate wallet from the same recovery phrase.';

  @override
  String get onboardingBip39PassphraseFieldLabel => 'BIP39 passphrase';

  @override
  String get onboardingBip39PassphraseHint => '1–100 characters';

  @override
  String get onboardingBip39PassphraseTitleOptional =>
      'BIP39 Passphrase (Optional)';

  @override
  String get onboardingBirthdayCantRemember => 'I can’t remember';

  @override
  String get onboardingBirthdayDateHint => 'mm/dd/yyyy';

  @override
  String get onboardingBirthdayDontRemember => 'I don’t remember';

  @override
  String get onboardingBirthdayEnterBlockHeight => 'Enter the block height';

  @override
  String get onboardingBirthdayEnterDate => 'Enter the date';

  @override
  String get onboardingBirthdayEnterMonth => 'Enter the month';

  @override
  String get onboardingBirthdayEstimateFailed =>
      'Could not estimate the wallet birthday height.';

  @override
  String onboardingBirthdayHeightAtLeast(String height) {
    return 'At least $height.';
  }

  @override
  String onboardingBirthdayHeightBetween(String min, String max) {
    return 'Between $min and $max.';
  }

  @override
  String get onboardingBirthdayInvalidHeight =>
      'Doesn\'t seem like a legit block height';

  @override
  String get onboardingBirthdayMetadataFailed =>
      'Could not load wallet birthday metadata.';

  @override
  String get onboardingBirthdayMobileEstimateFailed =>
      'Couldn\'t estimate a height for that date. Enter a block height instead.';

  @override
  String get onboardingBirthdayMonthHint => 'mm/yyyy';

  @override
  String get onboardingBirthdayPickDate => 'Pick a date';

  @override
  String get onboardingBirthdayPickMonth => 'Pick a month';

  @override
  String get onboardingBirthdaySelectDate => 'Select date';

  @override
  String get onboardingBirthdaySelectMonth => 'Select month';

  @override
  String get onboardingBirthdayStatusEstimating => 'Estimating height...';

  @override
  String get onboardingBirthdayStatusImporting => 'Importing wallet...';

  @override
  String get onboardingBirthdayStatusPausingSync => 'Pausing sync...';

  @override
  String get onboardingBirthdaySubtitleMobile =>
      'An estimate is enough — sync starts\nfrom there.';

  @override
  String get onboardingBirthdayTitle =>
      'Around when did you create your wallet?';

  @override
  String get onboardingBlockHeight => 'Block height';

  @override
  String get onboardingBlockHeightRequired =>
      'We need the current Zcash block height to create your wallet. Check your network connection and try again.';

  @override
  String get onboardingCheckingAccounts => 'Checking accounts...';

  @override
  String get onboardingConnectHardwareSubtitleDesktop =>
      'Select your hardware wallet.';

  @override
  String get onboardingConnectHardwareSubtitleMobile =>
      'Select your hardware device.';

  @override
  String get onboardingConnectHardwareTitle => 'Connect\nHardware Wallet';

  @override
  String get onboardingConnectHardwareWallet => 'Connect hardware wallet';

  @override
  String get onboardingConnectKeystone => 'Connect Keystone';

  @override
  String get onboardingContinueAnywayDesktop => 'Continue Anyway';

  @override
  String get onboardingCreatingWallet => 'Creating wallet...';

  @override
  String get onboardingCustomiseAccountSubtitle =>
      'Add personality to your account by setting an account name and choosing a profile picture.';

  @override
  String get onboardingDiscoverySubtitle =>
      'Choose the additional accounts to import.';

  @override
  String get onboardingDiscoveryTitle => 'Additional accounts found';

  @override
  String get onboardingDuplicateAccount =>
      'This account is already in your wallet.';

  @override
  String get onboardingDuplicateKeystoneAccount =>
      'This Keystone account is already in your wallet.';

  @override
  String get onboardingDuplicateLedgerAccount =>
      'This Ledger account is already in your wallet.';

  @override
  String get onboardingEditBip39Passphrase => 'Edit BIP39 passphrase';

  @override
  String get onboardingEnterPassword => 'Enter password';

  @override
  String get onboardingEstimating => 'Estimating...';

  @override
  String get onboardingFinishSetup => 'Finish setup';

  @override
  String get onboardingForgotPasscodeAreYouSure => 'Are you sure?';

  @override
  String get onboardingForgotPasscodeBody =>
      'If you can\'t remember your passcode, the only way to recover your account is to completely reset the Vizor app, which means deleting all accounts and requiring you to import accounts again. Unshared gift card links will be permanently lost.';

  @override
  String get onboardingForgotPasscodeCantBeUndone => 'This can\'t be undone.\n';

  @override
  String get onboardingForgotPasscodeContinueToReset =>
      'Continue to reset Vizor';

  @override
  String get onboardingForgotPasscodeProceed =>
      'Proceed on your responsibility.';

  @override
  String get onboardingForgotPasscodeTitle => 'Forgot Passcode?';

  @override
  String get onboardingForgotPasscodeUnbackedWarning =>
      'If you haven’t backed up an account’s secret passphrase, you can’t recover its funds after resetting Vizor.';

  @override
  String get onboardingForgotPassword => 'Forgot password?';

  @override
  String get onboardingGiftEducationClosing =>
      'Your wallet is ready. Learn how Zcash protects your privacy and which address to use.';

  @override
  String get onboardingGiftEducationSaveFailed =>
      'Unable to save your progress. Try again.';

  @override
  String get onboardingGoBackDesktop => 'Go Back';

  @override
  String get onboardingHardwareKeystoneOnly => 'Keystone wallet';

  @override
  String get onboardingHardwareLedgerOrKeystone => 'Ledger or Keystone wallet';

  @override
  String get onboardingIKnowHowToUseZcash => 'I know how to use Zcash';

  @override
  String get onboardingImport => 'Import';

  @override
  String get onboardingImportAcceptWordCounts =>
      'Accept 12, 15, 18, 21, or 24 words.';

  @override
  String get onboardingImportCheckFailedError =>
      'Couldn\'t check secret passphrase';

  @override
  String get onboardingImportCheckFailedRetry =>
      'That passphrase couldn\'t be checked. Try again.';

  @override
  String get onboardingImportChecksumError =>
      'These words are valid, but they do not form a valid secret passphrase. Check the order or replace any word that looks wrong.';

  @override
  String get onboardingImportClipboardEmpty => 'Clipboard is empty';

  @override
  String get onboardingImportClipboardReadError => 'Can\'t read the clipboard';

  @override
  String get onboardingImportEnterManuallySemantics =>
      'Enter secret passphrase manually';

  @override
  String get onboardingImportFromKeystone => 'Import from Keystone wallet';

  @override
  String get onboardingImportFromLedger => 'Import from Ledger wallet';

  @override
  String get onboardingImportInvalidPhraseError => 'Invalid secret passphrase';

  @override
  String get onboardingImportInvalidSecretPassphrase =>
      'Enter a valid secret passphrase with 12, 15, 18, 21, or 24 words.';

  @override
  String get onboardingImportManualCardSubtitle => 'Word by word.';

  @override
  String get onboardingImportManualCardTitle =>
      'Manually Enter\nSecret Passphrase';

  @override
  String get onboardingImportMethodSubtitle => 'Select the method you want.';

  @override
  String get onboardingImportMethodTitle => 'Import Account\nto Vizor';

  @override
  String get onboardingImportNoPhraseError => 'No secret passphrase found';

  @override
  String get onboardingImportPasteFromClipboard => 'Or paste from clipboard';

  @override
  String get onboardingImportPasteHelper =>
      'Accept 12, 15, 18, 21, or 24-word\nsecret passphrases';

  @override
  String get onboardingImportReadingClipboard => 'Reading clipboard data...';

  @override
  String get onboardingImportSecretPassphrase => 'Import secret passphrase';

  @override
  String get onboardingImportSecretPassphraseDescriptionDesktop =>
      'Vizor or any other Zcash wallet';

  @override
  String get onboardingImportSecretPassphraseDescriptionMobile =>
      'Vizor, ZODL, or any other wallet';

  @override
  String get onboardingImportWalletTitle => 'Import a Wallet';

  @override
  String get onboardingImportWalletTitleMobile => 'Import Wallet';

  @override
  String onboardingImportWordCountError(int count) {
    return 'A secret passphrase has 12, 15, 18, 21, or 24 words — found $count.';
  }

  @override
  String get onboardingIntroCard =>
      'Unlike Bitcoin or Ethereum, shielded Zcash transactions hide the sender, recipient, and amount — verified by cryptography, not trust.';

  @override
  String get onboardingIntroClosing =>
      'You\'re a few steps away from your first private wallet.\nLet\'s get you set up.';

  @override
  String get onboardingIntroClosingMobile =>
      'You\'re a few steps away from your first private wallet. Let\'s get you set up.';

  @override
  String get onboardingIntroSubtitle =>
      'Zcash (ZEC) built around financial privacy & self-custody.';

  @override
  String get onboardingIntroSubtitleMobile =>
      'Zcash (ZEC) built around financial\nprivacy & self-custody.';

  @override
  String get onboardingIntroTitle => 'The Shielded World';

  @override
  String get onboardingIntroTitleMobile => 'About Zcash';

  @override
  String get onboardingLinkVizorDesktop => 'Link Vizor Desktop';

  @override
  String get onboardingLinkVizorDesktopDescription =>
      'Scan & connect to Vizor Desktop';

  @override
  String onboardingLostPasswordBody(String resetAction, String importAction) {
    return 'If you\'ve lost your password, the only way to recover\nyour account is to $resetAction.\nThis deletes all accounts and unshared gift card links.\nYou will need to $importAction.';
  }

  @override
  String get onboardingLostPasswordImportAction => 'import accounts again';

  @override
  String get onboardingLostPasswordResetAction => 'completely reset Vizor app';

  @override
  String onboardingLostPasswordResetCountdown(int seconds) {
    return 'Reset after ${seconds}s...';
  }

  @override
  String get onboardingLostPasswordTitle => 'Lost password?';

  @override
  String get onboardingManualInvalidWord => 'Invalid secret passphrase word.';

  @override
  String get onboardingManualNextWord => 'Next word';

  @override
  String onboardingManualStoppedAt(String word) {
    return 'Stopped at \'$word\' — it isn\'t in the passphrase word list.';
  }

  @override
  String get onboardingManualSubtitle => 'Accept 12, 15, 18, 21 or 24 words';

  @override
  String get onboardingManualTitle => 'Enter your Secret Passphrase';

  @override
  String get onboardingManualUndoLastWord => 'Undo last word';

  @override
  String get onboardingNetworkCheckingEndpoint => 'Checking endpoint…';

  @override
  String get onboardingNetworkEndpointHelper =>
      'Use a lightwalletd server for this wallet’s network.';

  @override
  String get onboardingNetworkVerifyFailed =>
      'Couldn\'t verify that endpoint. Check the address and try again.';

  @override
  String get onboardingNext => 'Next';

  @override
  String get onboardingNotNow => 'Not now';

  @override
  String get onboardingPasscodeCreateTitle => 'Create Passcode';

  @override
  String get onboardingPasscodeDeleteSemantics => 'Delete digit';

  @override
  String onboardingPasscodeDigitSemantics(int digit) {
    return 'Digit $digit';
  }

  @override
  String get onboardingPasscodeHelpSemantics => 'Passcode help';

  @override
  String get onboardingPasscodeReEnter => 'Re-enter your passcode.';

  @override
  String get onboardingPasscodeSettingUp => 'Setting up your wallet...';

  @override
  String get onboardingRandomiseAccountPersona =>
      'Randomise account name and profile picture';

  @override
  String get onboardingRecoveringWallet => 'Recovering wallet...';

  @override
  String get onboardingResetAppFailed =>
      'Couldn\'t reset the app. Please try again.';

  @override
  String get onboardingResumeSetupFailed =>
      'Couldn\'t resume setup. Please try again.';

  @override
  String get onboardingRetrySetup => 'Retry setup';

  @override
  String get onboardingRetrying => 'Retrying';

  @override
  String get onboardingReviewClearSecretPassphrase => 'Clear secret passphrase';

  @override
  String get onboardingReviewConfirmContinue => 'Confirm & continue';

  @override
  String get onboardingReviewImportSubtitle =>
      'Review your secret passphrase\nbefore import starts.';

  @override
  String get onboardingReviewImportTitle => 'Review Import';

  @override
  String get onboardingSavingWallet => 'Saving wallet...';

  @override
  String get onboardingSecretPassphraseAboutToSee =>
      'You are about to see your Secret Passphrase.';

  @override
  String get onboardingSecretPassphraseAboutToSeeMobile =>
      'You are about to see your\nSecret Passphrase.';

  @override
  String get onboardingSecretPassphraseReveal => 'Reveal the phrase';

  @override
  String get onboardingSecretPassphraseRevealMobile => 'Reveal phrase';

  @override
  String get onboardingSecretPassphraseSubtitleDesktop =>
      'The master key to your wallet.';

  @override
  String get onboardingSecretPassphraseSubtitleMobile =>
      'The Master Key to your wallet.';

  @override
  String get onboardingSecretPassphraseWarning =>
      'This phrase is the master key to your funds. Keep it safe, keep it secret. If you lose it, no one can help you recover your wallet. Not even us.';

  @override
  String get onboardingSeedWordHint => 'Seed word';

  @override
  String get onboardingSetPasswordAndFinish => 'Set password & finish';

  @override
  String get onboardingSetPasswordPlaceholder => 'Min. 8 characters';

  @override
  String get onboardingSetPasswordSubtitle =>
      'Set password for signing in to Vizor wallet.';

  @override
  String get onboardingSettingPassword => 'Setting password...';

  @override
  String get onboardingSetupInterrupted =>
      'Setup interrupted. Retry to recover your wallet.';

  @override
  String get onboardingStepAddressTypes => 'Address types';

  @override
  String get onboardingStepImportContacts => 'Import contacts';

  @override
  String get onboardingStepIntroToZcash => 'Intro to Zcash';

  @override
  String get onboardingStepSetPassword => 'Set Password';

  @override
  String get onboardingStepWalletBirthdayHeight => 'Wallet Birthday Height';

  @override
  String get onboardingStopSyncing => 'Stop syncing...';

  @override
  String get onboardingStorageDbMigrationBody =>
      'Vizor needs to update the local wallet database before opening this version. Try again, or quit and restart Vizor.';

  @override
  String get onboardingStorageDbMigrationTitle =>
      'Unable to update wallet database';

  @override
  String get onboardingStorageKeyringLockedBody =>
      'Vizor needs access to the system keyring before it can open your wallet. Unlock the keyring, then try again.';

  @override
  String get onboardingStorageRetrySecureStorageFailed =>
      'Secure storage is still unavailable.';

  @override
  String get onboardingStorageRetryWalletDbFailed =>
      'The wallet database update still failed.';

  @override
  String get onboardingStorageSecureStorageLockedBody =>
      'Vizor needs access to secure storage before it can open your wallet. Unlock secure storage, then try again.';

  @override
  String get onboardingStorageSecureStorageLockedTitle =>
      'Secure storage is locked';

  @override
  String get onboardingStorageStartupFailureBody =>
      'Vizor could not load the local startup state. Try again, or quit and restart Vizor.';

  @override
  String get onboardingStorageStartupFailureDetail =>
      'Vizor could not load its startup state.';

  @override
  String get onboardingSubmitFailed => 'Couldn’t finish this step. Try again.';

  @override
  String get onboardingTellMeHowZcashWorks => 'Tell me how Zcash works';

  @override
  String get onboardingThingsKeepPrivacyBody =>
      'Some exchanges can\'t send to shielded addresses. If you\'re withdrawing from an exchange, use your transparent address. You can shield your ZEC after it arrives.';

  @override
  String get onboardingThingsKeepPrivacyTitle => 'How to keep privacy';

  @override
  String get onboardingThingsSubtitleMobile => 'Before you dive in.';

  @override
  String get onboardingThingsTimeToSyncBody =>
      'Your wallet syncs directly with the Zcash network instead of relying on a server. This protects your privacy, but takes a moment. Your funds are safe while the app catches up.';

  @override
  String get onboardingThingsTimeToSyncTitle => 'Time to sync';

  @override
  String get onboardingThingsToKnow => 'Things to know';

  @override
  String get onboardingUnknownHeightBody =>
      'If you continue without a wallet birthday, Vizor will scan from the earliest supported shielded height. This is safe, but the first sync can take a very long time.';

  @override
  String get onboardingUnknownHeightHint =>
      'Choosing even an approximate date will be much faster.';

  @override
  String get onboardingUnknownHeightTitle => 'Import from the earliest height?';

  @override
  String get onboardingUnlockBiometricReason => 'Unlock your wallet';

  @override
  String get onboardingUnlockDescription =>
      'Enter your password to open Vizor.';

  @override
  String get onboardingUnlockEnterPasscode =>
      'Enter your passcode to open Vizor';

  @override
  String get onboardingUnlockIncorrectPassword =>
      'Incorrect password. Try again.';

  @override
  String get onboardingUnlockOpenFailed =>
      'Couldn\'t open your wallet. Please try again.';

  @override
  String get onboardingUnlockOpening => 'Opening your wallet...';

  @override
  String get onboardingUnlockWelcomeBack => 'Welcome back';

  @override
  String get onboardingWalletLinkNetworkMismatch =>
      'This wallet link is for a different Zcash network.';

  @override
  String get onboardingWelcome => 'Welcome';

  @override
  String get onboardingWelcomeActivateGiftCard => 'Activate gift card';

  @override
  String get onboardingWelcomeGetStarted => 'Get started';

  @override
  String get onboardingWelcomeImportWallet => 'Import wallet';

  @override
  String get orchardMigrationTitle => 'The Orchard pool is closing';

  @override
  String get passcodeConfirmTitle => 'Confirm Passcode';

  @override
  String get passcodeIncorrect => 'Incorrect Passcode';

  @override
  String get passcodeSixDigits => '6 digits length';

  @override
  String get passcodesDidNotMatch => 'Passcodes didn\'t match. Try again.';

  @override
  String get passwordCheckFailed =>
      'Couldn\'t check your password. Please try again.';

  @override
  String get passwordConfirmLabel => 'Confirm password';

  @override
  String get passwordIncorrect => 'Incorrect password. Please try again.';

  @override
  String get passwordLabel => 'Password';

  @override
  String get passwordPolicyAscii =>
      'Use only English letters, numbers, and symbols.';

  @override
  String passwordPolicyMinLength(int min) {
    return 'Password must be at least $min characters.';
  }

  @override
  String get passwordPolicyMustDiffer => 'Use a different password.';

  @override
  String get passwordsDoNotMatch => 'Passwords do not match.';

  @override
  String get payAddToContacts => 'Add to contacts';

  @override
  String payAddressSemantics(String address) {
    return 'Address $address';
  }

  @override
  String get payAmountChooseAsset => 'Choose payment asset';

  @override
  String payAmountEnterIn(String symbol) {
    return 'Enter amount in $symbol';
  }

  @override
  String get payAmountEstimated => 'Estimated:';

  @override
  String get payAmountEstimatedSpend => 'Estimated spend';

  @override
  String get payAmountPayingFrom => 'Paying from your';

  @override
  String get payAmountPayingIn => 'Paying in';

  @override
  String get payBackHome => 'Home';

  @override
  String get payFetchingQuote => 'Fetching quote';

  @override
  String payIronwoodOnlyShortfall(String amount) {
    return 'Private payments use Ironwood ZEC only. You have $amount there.';
  }

  @override
  String get payNewAddressDetected => 'New address detected.';

  @override
  String get payNewAddressWarning =>
      'You haven\'t interacted with this address before.';

  @override
  String payRecentDaysAgo(int days) {
    return '${days}d ago';
  }

  @override
  String payRecentHoursAgo(int hours) {
    return '${hours}h ago';
  }

  @override
  String payRecentMinutesAgo(int minutes) {
    return '${minutes}m ago';
  }

  @override
  String get payRecentlySent => 'Recently sent';

  @override
  String get payRecents => 'Recents';

  @override
  String get payRecipientAddressHint => 'Paste an address or scan QR code';

  @override
  String get payRecipientAddressLabel => 'Recipient address';

  @override
  String get payRefreshingQuote => 'Refreshing quote';

  @override
  String get payReviewConfirmPay => 'Confirm & pay';

  @override
  String get payReviewConvertedAmount => 'Converted amount';

  @override
  String get payReviewPaying => 'Paying';

  @override
  String get payReviewQuoteExpired => 'Quote expired';

  @override
  String get payReviewQuoteExpiresIn => 'Quote expires in ';

  @override
  String get payReviewRefreshQuote => 'Refresh quote';

  @override
  String get payReviewRefreshTheQuote => 'Refresh the quote';

  @override
  String get payReviewReturnToPay => 'Return to pay';

  @override
  String get payReviewUnknownAddress => 'Unknown address';

  @override
  String get paySaveContactError => 'Couldn\'t save this contact. Try again.';

  @override
  String get payScanCaption => 'Scan the recipient address QR code';

  @override
  String get payScanPermissionTitle => 'Scan the recipient address';

  @override
  String get payScanQrSubtitle => 'Scan an address using camera';

  @override
  String get payScanQrTitle => 'Scan a QR code';

  @override
  String get paySelectRecipient => 'Select recipient';

  @override
  String get payStepRecipient => 'Recipient';

  @override
  String get payStepReview => 'Review';

  @override
  String get paySubmittedFailedBody =>
      'The payment could not be submitted. Try again.';

  @override
  String get paySubmittedGoToActivity => 'Go to activity';

  @override
  String get paySubmittedStatusUncertainNotice =>
      'The payment status is uncertain. Check Activity before trying again.';

  @override
  String get paySubmittedSubmittingBody =>
      'Submitting your payment to the network...';

  @override
  String get paySubmittedSubmittingTitle => 'Submitting payment...';

  @override
  String get paySubmittedSucceededBody =>
      'It will confirm on-chain shortly.\nTrack it in Activity.';

  @override
  String get paySubmittedSucceededTitle => 'Payment\nSubmitted';

  @override
  String get paySubmittedUnavailableNotice =>
      'We couldn\'t load this payment. Check Activity for its latest status.';

  @override
  String get paySubmittedUnavailableTitle => 'Payment unavailable';

  @override
  String get paySubmittedUncertainTitle => 'Payment status\nuncertain';

  @override
  String payTitleAmount(String symbol) {
    return 'Pay in $symbol';
  }

  @override
  String get paymentLinkAboveMaximumZec => 'Above your maximum ZEC';

  @override
  String get paymentLinkAccountChangedRedeemAgain =>
      'Active account changed. Redeem this gift card again to receive it in the new account.';

  @override
  String get paymentLinkAccountChangedReviewAmount =>
      'Active account changed. Review the gift card amount and fees again.';

  @override
  String get paymentLinkActiveAccountChangedReviewAmount =>
      'The active account changed. Review the amount and try again.';

  @override
  String get paymentLinkAlmostReadyHeading => 'Gift Card is\nalmost ready!';

  @override
  String get paymentLinkAlmostReadyReceivedHeading =>
      'Your Gift Card\nis almost ready!';

  @override
  String paymentLinkAlreadyClaimedToAccount(String accountName) {
    return 'This gift card was already claimed to $accountName.';
  }

  @override
  String paymentLinkAmountCurrencyDisabledSemantic(
    String currency,
    String reason,
  ) {
    return 'Enter amount in $currency. $reason';
  }

  @override
  String get paymentLinkAmountEnterDollars => 'Enter dollars';

  @override
  String get paymentLinkAmountInputSemantic => 'Gift card amount input';

  @override
  String get paymentLinkAmountStepSubtitleDesktop =>
      'Enter amount & select the design.';

  @override
  String get paymentLinkAmountStepSubtitleMobile =>
      'Enter amount & pick a design.';

  @override
  String get paymentLinkApproveAndCreate => 'Approve & create';

  @override
  String paymentLinkArchivedCount(int count) {
    return 'Archived ($count)';
  }

  @override
  String get paymentLinkArchivedHeading => 'Archived';

  @override
  String get paymentLinkArtworkChestCave => 'Chest in crystal cave';

  @override
  String get paymentLinkArtworkChestLava => 'Chest in lava cave';

  @override
  String get paymentLinkArtworkChristmasRide => 'Christmas ride';

  @override
  String get paymentLinkArtworkCoin => 'Zcash coin';

  @override
  String get paymentLinkArtworkCrystal => 'Crystal';

  @override
  String get paymentLinkArtworkDiamond => 'Diamond';

  @override
  String get paymentLinkArtworkDragon => 'Dragon';

  @override
  String get paymentLinkArtworkGift => 'Gift box';

  @override
  String get paymentLinkArtworkGoldenOrnament => 'Golden ornament';

  @override
  String get paymentLinkArtworkKnightMagic => 'Magic knight';

  @override
  String get paymentLinkArtworkRogueCat => 'Rogue cat';

  @override
  String get paymentLinkArtworkRuby => 'Ruby';

  @override
  String get paymentLinkArtworkSnowAngel => 'Snow angel';

  @override
  String get paymentLinkAvailabilityCheckingDescription =>
      'Your claim result is not confirmed yet. Check again shortly.';

  @override
  String get paymentLinkAvailabilityCheckingResult => 'Checking result';

  @override
  String get paymentLinkAvailabilityClaim => 'Claim';

  @override
  String get paymentLinkAvailabilityClaimFailed => 'Claim failed';

  @override
  String get paymentLinkAvailabilityFailedDescription =>
      'Your claim did not complete. Check the card before trying again.';

  @override
  String get paymentLinkAvailabilityNoBalance => 'No balance';

  @override
  String get paymentLinkAvailabilityNoBalanceDescription =>
      'This gift card is empty, or its balance doesn’t cover the network fee.';

  @override
  String get paymentLinkAvailabilityReadyDescription =>
      'This gift card is ready to claim.';

  @override
  String get paymentLinkAvailabilityRejectedDescription =>
      'The network did not accept this claim. Check its status before trying again.';

  @override
  String get paymentLinkBackToGiftCard => 'Back to gift card';

  @override
  String get paymentLinkBatchAddCard => 'Add a card';

  @override
  String get paymentLinkBatchCardsInGroup => 'Cards in this group';

  @override
  String get paymentLinkBatchCheckFailed => 'Couldn’t check every card';

  @override
  String get paymentLinkBatchCheckingUse => 'Checking card use…';

  @override
  String get paymentLinkBatchChooseLocation => 'Choose location';

  @override
  String paymentLinkBatchCopyLinkSemantic(String number) {
    return 'Copy link for card $number';
  }

  @override
  String paymentLinkBatchCountSemantic(int max) {
    return 'Number of cards, 2 to $max';
  }

  @override
  String paymentLinkBatchCreated(String date) {
    return 'Created $date';
  }

  @override
  String get paymentLinkBatchDetailsNotSaved =>
      'Card details could not be saved. Try again.';

  @override
  String get paymentLinkBatchFeeChanged =>
      'The network fee changed. Review the new total.';

  @override
  String get paymentLinkBatchFundedNotSaved =>
      'Funding was sent, but the cards could not be saved. Try again before closing Vizor.';

  @override
  String paymentLinkBatchGiftCardsCount(int count) {
    return '$count gift cards';
  }

  @override
  String get paymentLinkBatchLinksShareableLater =>
      'Links become shareable once the payment confirms.';

  @override
  String get paymentLinkBatchMessageOptional => 'Message (optional)';

  @override
  String get paymentLinkBatchMessageOptionalEveryCard =>
      'Message (optional), appears on every card';

  @override
  String get paymentLinkBatchNoneFunded =>
      'No cards were funded. Review the amount and try again.';

  @override
  String get paymentLinkBatchNotAllReady =>
      'Not every card in this group is ready. Don’t share any links until they all are.';

  @override
  String get paymentLinkBatchOverBalance =>
      'Reduce the amount or number of cards to fit your available balance.';

  @override
  String get paymentLinkBatchPaymentUnconfirmed =>
      'Vizor hasn’t confirmed that the payment was sent. Keep these cards and check again before sharing any links.';

  @override
  String get paymentLinkBatchPrepareFailed =>
      'These cards could not be prepared.';

  @override
  String get paymentLinkBatchPreviousAccount =>
      'Cards were created under the previous account. Switch back to view them.';

  @override
  String get paymentLinkBatchQuoteNotReady =>
      'Available balance is still loading. Try again after wallet sync.';

  @override
  String get paymentLinkBatchRejectedKeystoneSapling =>
      'This group would spend older Sapling funds, which your Keystone can’t sign. Try fewer cards or a smaller amount per card.';

  @override
  String get paymentLinkBatchRejectedKeystoneSignatureLimit =>
      'This group needs more inputs than your Keystone can sign at once. Try fewer cards or a smaller amount per card.';

  @override
  String paymentLinkBatchRejectedLedgerRecipientLimit(String max) {
    return 'This group has more shielded recipients than your Ledger can display (maximum $max). Try fewer cards or a smaller amount per card.';
  }

  @override
  String get paymentLinkBatchRejectedLedgerSapling =>
      'This group would spend older Sapling funds, which your Ledger can’t sign. Try fewer cards or a smaller amount per card.';

  @override
  String get paymentLinkBatchRejectedLedgerTooLarge =>
      'This group is too large for your Ledger to sign. Try fewer cards or a smaller amount per card.';

  @override
  String get paymentLinkBatchRejectedNotOneTransaction =>
      'This group can’t be funded in one transaction. Try fewer cards or a smaller amount per card.';

  @override
  String get paymentLinkBatchRejectedVaultSapling =>
      'This group would spend older Sapling funds, which Vizor Vault can’t sign in a group. Try fewer cards or a smaller amount per card.';

  @override
  String get paymentLinkBatchRejectedVaultTooLarge =>
      'This group is too large for Vizor Vault to sign at once. Try fewer cards or a smaller amount per card.';

  @override
  String get paymentLinkBatchRemoveCard => 'Remove a card';

  @override
  String paymentLinkBatchRowSemantic(
    String number,
    String status,
    String failed,
  ) {
    String _temp0 = intl.Intl.selectLogic(failed, {
      'true': ', update failed',
      'other': '',
    });
    return 'Card $number, $status$_temp0';
  }

  @override
  String paymentLinkBatchRowTitle(String number) {
    return 'Card $number';
  }

  @override
  String get paymentLinkBatchRowUpdateFailed => 'Couldn’t update';

  @override
  String get paymentLinkBatchSaveAllCsv => 'Save all links as CSV';

  @override
  String get paymentLinkBatchSaveLinksTitle => 'Save gift card links';

  @override
  String get paymentLinkBatchSaveLinksWarning =>
      'Anyone with this file can claim these cards. Save it somewhere private.';

  @override
  String paymentLinkBatchShowQrSemantic(String number) {
    return 'Show QR code for card $number';
  }

  @override
  String get paymentLinkBatchUncertain =>
      'Vizor couldn’t confirm the payment was sent. Check this group in Gift Cards before creating another.';

  @override
  String get paymentLinkBatchUseNotChecked => 'Card use not checked yet';

  @override
  String get paymentLinkBulkAmountPerCard => 'Amount per card';

  @override
  String get paymentLinkBulkBalanceLoading => 'Balance loading';

  @override
  String get paymentLinkBulkCardDesign => 'Card design';

  @override
  String paymentLinkBulkCountSemantic(int count) {
    return '$count cards';
  }

  @override
  String paymentLinkBulkCreateCards(int count) {
    return 'Create $count cards';
  }

  @override
  String get paymentLinkBulkCreateMultiple => 'Create multiple cards';

  @override
  String get paymentLinkBulkDifferentDesign => 'Different design on each card';

  @override
  String get paymentLinkBulkEditCards => 'Edit cards';

  @override
  String paymentLinkBulkLedgerLimit(int max) {
    return 'Create up to $max cards at once with Ledger.';
  }

  @override
  String paymentLinkBulkReviewCards(int count) {
    return 'Review $count cards';
  }

  @override
  String paymentLinkBulkZecAvailable(String amount) {
    return '$amount ZEC available';
  }

  @override
  String get paymentLinkCardAmountLabel => 'Card amount';

  @override
  String get paymentLinkCardBalanceCheckFailed =>
      'Card balance could not be checked. Try again.';

  @override
  String paymentLinkCardDesignSemantic(String design) {
    return '$design card design';
  }

  @override
  String get paymentLinkCardFeeHelpText =>
      'Includes the creation fee and the fee reserved for claiming.';

  @override
  String get paymentLinkCardFeeLabel => 'Card fee (deposit + redeem)';

  @override
  String get paymentLinkCardRemoveFailed =>
      'Card could not be removed. Try again.';

  @override
  String get paymentLinkCardStatusCheckFailed =>
      'Card status could not be checked. Try again.';

  @override
  String get paymentLinkCardUnreadable => 'This card could not be read.';

  @override
  String get paymentLinkCardUpdateFailed =>
      'Card could not be updated. Try again.';

  @override
  String get paymentLinkCardsLoadFailed => 'Gift cards could not be loaded.';

  @override
  String paymentLinkCheckProgress(String phase, String percent) {
    String _temp0 = intl.Intl.selectLogic(phase, {
      'finding': 'Finding the gift',
      'other': 'Checking the gift',
    });
    return '$_temp0… $percent%';
  }

  @override
  String get paymentLinkCheckStatus => 'Check status';

  @override
  String paymentLinkCheckedHoursAgo(int hours) {
    return 'Checked ${hours}h ago';
  }

  @override
  String get paymentLinkCheckedJustNow => 'Checked just now';

  @override
  String paymentLinkCheckedMinutesAgo(int minutes) {
    return 'Checked ${minutes}m ago';
  }

  @override
  String paymentLinkCheckedOnDate(String date) {
    return 'Checked $date';
  }

  @override
  String get paymentLinkCheckingGiftEllipsis => 'Checking the gift…';

  @override
  String get paymentLinkCheckingGiftFull => 'Checking the gift… 100%';

  @override
  String get paymentLinkChooseReceivingAccount => 'Choose receiving account';

  @override
  String get paymentLinkClaimAccountPrepareFailed =>
      'Couldn’t prepare this gift. Try again or choose another account.';

  @override
  String get paymentLinkClaimActionCreateAccount =>
      'Create an account to claim';

  @override
  String get paymentLinkClaimActionCreateWallet => 'Create a wallet to claim';

  @override
  String get paymentLinkClaimActionExistingWallet =>
      'Claim with an existing wallet';

  @override
  String paymentLinkClaimAfterFee(String amount) {
    return 'Claim $amount ZEC after the fee';
  }

  @override
  String get paymentLinkClaimCheckingDescription =>
      'Checking whether this gift card\nhas already been claimed.';

  @override
  String get paymentLinkClaimCheckingHeading => 'Checking your\ngift card';

  @override
  String get paymentLinkClaimFailedMaybePending =>
      'Gift card claim failed. It may still be waiting for confirmation or may already be spent.';

  @override
  String get paymentLinkClaimFailureToast => 'Couldn’t redeem your gift card.';

  @override
  String get paymentLinkClaimGiftButton => 'Claim gift';

  @override
  String get paymentLinkClaimInFlightError =>
      'This gift card is already being received.';

  @override
  String get paymentLinkClaimOtherNetworkError =>
      'This gift card is for a different Zcash network.';

  @override
  String get paymentLinkClaimQueueFull =>
      'Too many gift cards are waiting. Finish another card first.';

  @override
  String get paymentLinkClaimResultNotConfirmed =>
      'Claim result is not confirmed. Check its status.';

  @override
  String get paymentLinkClaimSaveFailed => 'Couldn’t save the card. Try again.';

  @override
  String get paymentLinkClaimStatusAlreadyClaimed =>
      'This gift has already been claimed.';

  @override
  String get paymentLinkClaimStatusAskSender => 'Ask the sender for a new one.';

  @override
  String get paymentLinkClaimStatusCheckConnection =>
      'Check your connection and try again.';

  @override
  String get paymentLinkClaimStatusCreateAccountNow =>
      'You can create your account now.';

  @override
  String get paymentLinkClaimStatusCreateAccountOrUseOne =>
      'Create an account or use one you have to claim it.';

  @override
  String get paymentLinkClaimStatusCreateWalletNow =>
      'You can create your wallet now.';

  @override
  String get paymentLinkClaimStatusCreateWalletOrUseOne =>
      'Create a wallet or use one you have to claim it.';

  @override
  String get paymentLinkClaimStatusGiftFound => 'Gift found';

  @override
  String paymentLinkClaimStatusGiftFoundAfterFee(String amount) {
    return 'Gift found: $amount ZEC after the fee';
  }

  @override
  String get paymentLinkClaimStatusMayNotBeFunded =>
      'The sender may not have funded it yet.';

  @override
  String get paymentLinkClaimStatusNetworkUnreachable =>
      'We couldn’t reach the network.';

  @override
  String get paymentLinkClaimStatusOtherNetwork =>
      'This gift card is for a different network.';

  @override
  String paymentLinkClaimStatusWaitingDeposit(int count, int target) {
    return 'Waiting for the deposit to confirm · $count of $target';
  }

  @override
  String get paymentLinkClaimSubmitted => 'Gift claim submitted';

  @override
  String get paymentLinkClaimTheGift => 'Claim the gift';

  @override
  String get paymentLinkClaimTheGiftCard => 'Claim the gift card';

  @override
  String get paymentLinkClaimWaitingDescription =>
      'Your gift will be ready to claim shortly.';

  @override
  String get paymentLinkClaimedElsewhereDescription =>
      'This card was claimed in another wallet first. Your balance hasn\'t changed.';

  @override
  String get paymentLinkClaimedElsewhereLabel => 'Claimed elsewhere';

  @override
  String get paymentLinkClaiming => 'Claiming…';

  @override
  String get paymentLinkClearClipboardLabel => 'Clear clipboard';

  @override
  String get paymentLinkClickToRevealMessage =>
      'Click on the card to reveal the message.';

  @override
  String get paymentLinkClickToRevealShort => 'Click on the card to reveal';

  @override
  String get paymentLinkConfirmGiftCardTitle => 'Confirm Gift Card';

  @override
  String get paymentLinkCopyLinkAgainHint =>
      'You can copy this link again from Settings → My gift cards.';

  @override
  String get paymentLinkCopyLinkSemanticLabel => 'Copy gift card link';

  @override
  String get paymentLinkCopying => 'Copying…';

  @override
  String get paymentLinkCostAdditionalZecNeeded => 'Additional ZEC needed';

  @override
  String paymentLinkCostAtLeast(String amount) {
    return 'At least $amount';
  }

  @override
  String get paymentLinkCostCalculatingFee => 'Calculating network fee';

  @override
  String paymentLinkCostCardsMultiplier(int count) {
    return '× $count cards';
  }

  @override
  String get paymentLinkCostMessageOnEveryCard => 'Message on every card';

  @override
  String get paymentLinkCostPerCard => 'Per card';

  @override
  String paymentLinkCostPerCardBreakdown(String amount, String fee) {
    return '$amount ZEC + $fee ZEC redeem fee';
  }

  @override
  String get paymentLinkCostWaitingForSync => 'Waiting for sync';

  @override
  String get paymentLinkCostYouWillSpend => 'You will spend';

  @override
  String get paymentLinkCreateCardButton => 'Create card';

  @override
  String get paymentLinkCreateCardLabel => 'Create a card';

  @override
  String get paymentLinkCreateGiftCardTitle => 'Create Gift Card';

  @override
  String get paymentLinkCreateNewCard => 'Create new card';

  @override
  String get paymentLinkCreationFailed =>
      'Gift card creation failed. Try again.';

  @override
  String get paymentLinkDeleteMessageSemantic => 'Delete gift card message';

  @override
  String get paymentLinkEmptyTitle => 'No Gift Cards yet';

  @override
  String get paymentLinkEnterValidAmount => 'Enter a valid gift card amount.';

  @override
  String get paymentLinkEntryExplainAccountDesktop =>
      'Redeem the card to create a new account with the card’s balance in your wallet.';

  @override
  String get paymentLinkEntryExplainWalletDesktop =>
      'Once the card is redeemed, we will create a new Vizor wallet with the card’s balance.';

  @override
  String get paymentLinkEntryExplanationAccount =>
      'Create a new account to receive the card’s balance.';

  @override
  String get paymentLinkEntryExplanationWallet =>
      'Create a new Vizor wallet to receive the card’s balance.';

  @override
  String get paymentLinkEntrySubtitle =>
      'Copy the card link you’ve\nreceived, and paste it below.';

  @override
  String get paymentLinkEntryTitleAccount =>
      'Create account by redeeming Vizor Gift Card';

  @override
  String get paymentLinkEntryTitleWallet =>
      'Create wallet by redeeming Vizor Gift Card';

  @override
  String get paymentLinkExportNotReady =>
      'All cards must be ready before exporting links.';

  @override
  String get paymentLinkExportStatusChanged =>
      'The account or card status changed. Check the cards and try again.';

  @override
  String get paymentLinkFeeEstimateFailed =>
      'Card fee could not be estimated. Try again.';

  @override
  String get paymentLinkFeeEstimatedAfterSync =>
      'Card fee will be estimated when wallet sync completes.';

  @override
  String get paymentLinkFeeHelpSemantic => 'About the gift card fee';

  @override
  String get paymentLinkFeeHelpTextLong =>
      'Includes the fee to fund the gift card and the fee reserved for the recipient to claim it.';

  @override
  String get paymentLinkFeeUpdateFailed =>
      'Card fee could not be updated. Return to the amount step and try again.';

  @override
  String get paymentLinkFiatLoadingSemantic => 'Fiat value loading';

  @override
  String get paymentLinkFlipCardSemanticLabel => 'Flip gift card';

  @override
  String get paymentLinkFundingExpired =>
      'Gift card funding expired. Create it again.';

  @override
  String get paymentLinkFundingIncompleteStatus => 'Funding incomplete';

  @override
  String get paymentLinkFundingNeedsAttention =>
      'Gift card funding needs attention';

  @override
  String get paymentLinkFundingSentCardNotSaved =>
      'Funding was sent, but the gift card could not be saved. Try again before closing Vizor.';

  @override
  String get paymentLinkFundingStillVerifying =>
      'Funding is still being verified. Vizor will keep checking it.';

  @override
  String get paymentLinkFundingStorageNeedsSync =>
      'Funding was sent, but local transaction storage needs to sync.';

  @override
  String get paymentLinkGiftAmountLabel => 'Gift amount';

  @override
  String paymentLinkGiftCardDesignSemantic(String design) {
    return 'Gift card, $design design';
  }

  @override
  String get paymentLinkGiftCardMessageSemantic => 'Gift card message';

  @override
  String get paymentLinkGiftCardsLowerBreadcrumb => 'Gift cards';

  @override
  String get paymentLinkGiftCardsTitle => 'Gift Cards';

  @override
  String get paymentLinkGiftMessageLabel => 'Gift message';

  @override
  String get paymentLinkGroupConfirmingPayment => 'Confirming payment';

  @override
  String get paymentLinkGroupEntryForGroup => 'For a group';

  @override
  String get paymentLinkGroupEntryGroupSemantic => 'Create cards for a group';

  @override
  String paymentLinkGroupEntryLedgerSemantic(int max) {
    return 'Create multiple cards, up to $max with Ledger';
  }

  @override
  String get paymentLinkGroupEntryMultipleCards => 'Multiple cards';

  @override
  String paymentLinkGroupEntryUpToWithLedger(int max) {
    return 'Up to $max with Ledger';
  }

  @override
  String get paymentLinkGroupNotFunded =>
      'This group wasn’t funded. Create it again.';

  @override
  String get paymentLinkGroupOtherAccount =>
      'This group belongs to another account. Switch accounts to view it.';

  @override
  String get paymentLinkGroupPaymentPending => 'Payment status pending';

  @override
  String get paymentLinkGroupSomeNotReady => 'Some cards aren’t ready';

  @override
  String get paymentLinkGroupsHeading => 'Groups';

  @override
  String get paymentLinkHideCard => 'Hide card';

  @override
  String get paymentLinkHowDesktopStepCreate =>
      'Enter amount to gift, pick a design, add a message (optional) and create your Card with a single click.';

  @override
  String get paymentLinkHowDesktopStepRedeem =>
      'Recipient can redeem the Card in their Vizor wallet using the Link. The sender covers the deposit and redeem fees, so the recipient receives the full Card amount.';

  @override
  String get paymentLinkHowDesktopStepShare =>
      'After the card is created, you will get a unique Link containing its claim secret. Send it only to the intended recipient.';

  @override
  String get paymentLinkHowGiftCardsWork => 'How gift cards work';

  @override
  String get paymentLinkHowItWorksSubtitle =>
      'A great way to celebrate anything.';

  @override
  String get paymentLinkHowItWorksTitle => 'How Gift Cards work';

  @override
  String get paymentLinkHowStepCreate =>
      'Enter an amount, pick a design, and add an optional message.';

  @override
  String get paymentLinkHowStepRedeem =>
      'The recipient opens the link in Vizor and claims the full card amount. The sender covers both fees.';

  @override
  String get paymentLinkHowStepShare =>
      'Once funding reaches the network, copy the unique link and send it only to the intended recipient.';

  @override
  String get paymentLinkHowTheCardWorks => 'How the gift card works';

  @override
  String get paymentLinkIntakeCouldNotOpen =>
      'Gift card link could not be opened.';

  @override
  String get paymentLinkIntakeQueueFull =>
      'Too many gift card links are waiting to open.';

  @override
  String get paymentLinkInterruptedCheckMessage =>
      'Card check was interrupted. Try again.';

  @override
  String get paymentLinkInvalidSubtitle => 'Copy the link & try again';

  @override
  String get paymentLinkInvalidTitle => 'The link doesn’t look legit.';

  @override
  String get paymentLinkKeystoneBroadcastFailed =>
      'Gift card funding could not be broadcast.';

  @override
  String get paymentLinkKeystoneBroadcastingTitle =>
      'Broadcasting gift card funding';

  @override
  String get paymentLinkKeystoneCreatingGiftCard => 'Creating your gift card…';

  @override
  String get paymentLinkKeystoneFundingUncertain =>
      'The funding status is uncertain. Check activity before trying again.';

  @override
  String get paymentLinkKeystoneScanCaption =>
      'Scan the QR code on your Keystone to finish creating';

  @override
  String get paymentLinkKeystoneSignTitle => 'Sign gift card on Keystone';

  @override
  String get paymentLinkKeystoneSigningFailed =>
      'Gift card signing could not be completed.';

  @override
  String get paymentLinkLeaveSaveMany =>
      'Save these gift cards before leaving this screen.';

  @override
  String get paymentLinkLeaveSaveOne =>
      'Save this gift card before leaving this screen.';

  @override
  String get paymentLinkLedgerFundingExpired =>
      'This gift card transaction expired or was rejected. Go back to create a new gift card.';

  @override
  String get paymentLinkLedgerFundingRejected =>
      'The gift card funding was rejected on your Ledger.';

  @override
  String get paymentLinkLedgerSavedForRecovery =>
      'Gift card funding is saved for recovery. Try again to check its status and finish saving.';

  @override
  String get paymentLinkLinkCopied => 'Gift link copied';

  @override
  String get paymentLinkLinkCopiedStatusFailed =>
      'Gift link copied, but its status could not be updated.';

  @override
  String get paymentLinkLinkCopyFailed => 'Gift link could not be copied.';

  @override
  String get paymentLinkLinksSaveFailed =>
      'Gift card links could not be saved. Try again.';

  @override
  String get paymentLinkLinksSaved => 'Gift card links saved';

  @override
  String get paymentLinkLoadingGiftCard => 'Loading gift card';

  @override
  String get paymentLinkLongSyncBody =>
      'Vizor needs to scan more history than usual before it can verify the balance. This is safe, but it may take a long time.';

  @override
  String get paymentLinkLongSyncConfirm => 'Check gift card';

  @override
  String get paymentLinkLongSyncSupporting =>
      'You can go back without starting the scan.';

  @override
  String get paymentLinkLongSyncTitle => 'This gift card may take a while';

  @override
  String get paymentLinkMemoOptionalSubtitle =>
      'Attach a short encrypted memo (optional).';

  @override
  String get paymentLinkMessageAttachedTitle => 'Message attached.';

  @override
  String get paymentLinkMessageInputSemantic => 'Gift card message input';

  @override
  String get paymentLinkMessageStepTitle => 'Enter a message';

  @override
  String get paymentLinkMessageTooLarge =>
      'This message is too large. Try using fewer complex emoji.';

  @override
  String get paymentLinkMyCards => 'My Cards';

  @override
  String get paymentLinkNewGiftCardRequired => 'New gift card required';

  @override
  String get paymentLinkNoActiveAccountAvailable =>
      'No active account is available.';

  @override
  String get paymentLinkNoCreatedCardsText => 'No created cards yet.';

  @override
  String get paymentLinkNoReceivedCardsText => 'No received cards yet.';

  @override
  String get paymentLinkOpenGroupChecking => 'Checking';

  @override
  String paymentLinkOpenGroupCreated(String date) {
    return 'created $date';
  }

  @override
  String paymentLinkOpenGroupEach(String amount) {
    return '$amount each';
  }

  @override
  String paymentLinkOpenGroupSemantic(int count) {
    return 'Open group of $count gift cards';
  }

  @override
  String get paymentLinkPasteLabel => 'Paste card link';

  @override
  String get paymentLinkPrivacyModeOff => 'Turn off privacy mode';

  @override
  String get paymentLinkPrivacyModeOn => 'Turn on privacy mode';

  @override
  String get paymentLinkQrCardHeading => 'You’ve\ngot ZEC';

  @override
  String get paymentLinkQrCardScanToRedeem => 'Scan to redeem';

  @override
  String get paymentLinkQrCardSemantic => 'Gift card QR code';

  @override
  String get paymentLinkQrCouldNotBeGenerated =>
      'QR code could not be generated';

  @override
  String get paymentLinkQrExpandSemantic =>
      'Show gift card QR code full screen';

  @override
  String get paymentLinkQrSaveFailed => 'Gift card QR could not be saved.';

  @override
  String get paymentLinkQrSaved => 'Gift card QR saved';

  @override
  String get paymentLinkQrSavedStatusFailed =>
      'Gift card QR saved, but its status could not be updated.';

  @override
  String get paymentLinkReadyHeading => 'Ready to share';

  @override
  String get paymentLinkReceiveFinishFailed =>
      'Couldn\'t finish receiving this gift. Try again to check its status.';

  @override
  String get paymentLinkReceiveToLabel => 'Receive to';

  @override
  String get paymentLinkReceivedCardsLoadFailed =>
      'Received gift cards could not be loaded.';

  @override
  String get paymentLinkReceivedGiftHeading => 'You’ve received a gift!';

  @override
  String get paymentLinkReceivedHeadingDesktop =>
      'You’ve received\na gift card!';

  @override
  String get paymentLinkReceivingAccountChangedReopen =>
      'Receiving account changed. Open the gift card again to continue.';

  @override
  String get paymentLinkReceivingAccountChangedRetry =>
      'Receiving account changed. Try again to check this gift.';

  @override
  String get paymentLinkReceivingStatus => 'Receiving…';

  @override
  String get paymentLinkRedeemCardLabel => 'Redeem a card';

  @override
  String get paymentLinkRedeemCardStepTitle => 'Redeem the card';

  @override
  String get paymentLinkRedeemPasteOrScan =>
      'Paste a card link or scan its QR code.';

  @override
  String get paymentLinkRedeemSubtitle =>
      'Copy the card link you’ve received, and paste it below.';

  @override
  String get paymentLinkRedeemTheCardTitle => 'Redeem the Card';

  @override
  String paymentLinkRemovalWarningCheckFailed(String action) {
    String _temp0 = intl.Intl.selectLogic(action, {
      'reset': 'resetting Vizor',
      'other': 'removing this account',
    });
    return 'Couldn\'t check for unshared gift card links. Copy any links you still need before $_temp0.';
  }

  @override
  String paymentLinkRemovalWarningUnshared(int count, String subject) {
    String _temp0 = intl.Intl.selectLogic(subject, {
      'reset': 'Resetting Vizor',
      'other': 'Removing this account',
    });
    String _temp1 = intl.Intl.selectLogic(subject, {
      'reset': 'Resetting Vizor',
      'other': 'Removing this account',
    });
    String _temp2 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count funded gift card links have not been shared. $_temp0 loses them. Copy the links first.',
      one:
          '1 funded gift card link has not been shared. $_temp1 loses it. Copy the link first.',
    );
    return '$_temp2';
  }

  @override
  String get paymentLinkRemoveCardLabel => 'Remove card';

  @override
  String get paymentLinkRemoveCardSupporting => 'This can\'t be undone.';

  @override
  String get paymentLinkRemoveCardTitle => 'Remove this card?';

  @override
  String get paymentLinkRestoreCard => 'Restore card';

  @override
  String get paymentLinkRevealMessageSemanticLabel =>
      'Reveal gift card message';

  @override
  String get paymentLinkReviewAndConfirm => 'Review & confirm';

  @override
  String get paymentLinkReviewCardTitle => 'Review a Card';

  @override
  String get paymentLinkSaveQrCode => 'Save QR code';

  @override
  String get paymentLinkSaving => 'Saving…';

  @override
  String get paymentLinkScanAgainOrPaste =>
      'Scan again or paste another card link.';

  @override
  String get paymentLinkScanCameraHint =>
      'Connect a camera to scan the gift card QR code, or go back to paste the card link.';

  @override
  String get paymentLinkScanNotGiftCard => 'This isn\'t a gift card QR code.';

  @override
  String get paymentLinkScanOtherNetwork =>
      'This gift card is for a different network.';

  @override
  String get paymentLinkScanSheetSemantic => 'Scan the gift card QR code';

  @override
  String get paymentLinkScanSheetTitle => 'Scan gift card QR';

  @override
  String get paymentLinkScanShowQrToCamera =>
      'Show the gift card QR code to your camera';

  @override
  String paymentLinkSenderMessageSemantic(String message) {
    return 'Sender message: $message; Show gift card front';
  }

  @override
  String get paymentLinkShareCard => 'Share card';

  @override
  String get paymentLinkShareFailed => 'Gift link could not be shared.';

  @override
  String get paymentLinkShareFailedCopyInstead =>
      'Couldn\'t share this gift card. Copy the link instead.';

  @override
  String get paymentLinkShareGiftCardTitle => 'Share Gift Card';

  @override
  String get paymentLinkShareLinkInstruction =>
      'Share this link with the intended recipient so they can claim the Card using their Vizor app.';

  @override
  String get paymentLinkShareLinkInstructionDesktop =>
      'Share this link with the intended recipient so they\ncan claim the Card using their Vizor app.';

  @override
  String get paymentLinkShareSheetTitle => 'Share gift card';

  @override
  String get paymentLinkShareWaitingDescription =>
      'We’re getting your gift card ready to share.';

  @override
  String get paymentLinkSharedStatusFailed =>
      'Gift card shared, but its status could not be updated.';

  @override
  String get paymentLinkSharing => 'Sharing…';

  @override
  String get paymentLinkShowCardFrontSemantic => 'Show gift card front';

  @override
  String get paymentLinkShowHowCardsWork => 'Show how gift cards work';

  @override
  String get paymentLinkShowQrSemantic => 'Show gift card QR code';

  @override
  String get paymentLinkSkipMessage => 'Skip message';

  @override
  String get paymentLinkStartTyping => 'Start typing…';

  @override
  String get paymentLinkStartWritingMessage =>
      'Start writing gift card message';

  @override
  String get paymentLinkStepAddMessage => 'Add Message';

  @override
  String get paymentLinkStepCreate => 'Create';

  @override
  String get paymentLinkStepReview => 'Review';

  @override
  String get paymentLinkStillNotSaved =>
      'The gift card still could not be saved. Try again before closing Vizor.';

  @override
  String get paymentLinkTapToRevealMessage =>
      'Tap on the card to reveal the message.';

  @override
  String get paymentLinkTapToRevealMessageTwoLines =>
      'Tap on the card to reveal\nthe message.';

  @override
  String get paymentLinkTotalAmountHelpSemantic =>
      'About the total gift card amount';

  @override
  String get paymentLinkTotalDeductedLabel => 'Total amount deducted';

  @override
  String get paymentLinkTrySavingAgain => 'Try saving again';

  @override
  String get paymentLinkUnusedSectionLabel => 'Unused';

  @override
  String get paymentLinkUsageAllUsed => 'All used';

  @override
  String get paymentLinkUsageAmountMismatch =>
      'The observed funding amount does not match the expected card funding.';

  @override
  String get paymentLinkUsageAwaitingConfirmation =>
      'Your link is ready to share. Usage tracking will begin once the funding transaction is confirmed.';

  @override
  String paymentLinkUsageCardUse(String label, String suffix) {
    String _temp0 = intl.Intl.selectLogic(suffix, {
      'checking': ' · Checking…',
      'failed': ' · Update failed',
      'other': '',
    });
    return 'Card use: $label$_temp0';
  }

  @override
  String get paymentLinkUsageFundingNotObserved =>
      'The funding transaction could not yet be verified in the tracking history.';

  @override
  String paymentLinkUsageLastChecked(String time) {
    return 'Last checked: $time';
  }

  @override
  String get paymentLinkUsageMissingFundingInfo =>
      'The saved funding information is incomplete, so usage could not be verified.';

  @override
  String get paymentLinkUsageNotEnoughInfo =>
      'There is not enough information yet to verify whether this card has been used.';

  @override
  String get paymentLinkUsageScanIncomplete =>
      'The tracking history has not yet reached the funding transaction.';

  @override
  String paymentLinkUsageSemantics(
    String label,
    String state,
    String hasExplanation,
    String explanation,
  ) {
    String _temp0 = intl.Intl.selectLogic(state, {
      'checking': '. Checking',
      'failed': '. Update failed',
      'other': '',
    });
    String _temp1 = intl.Intl.selectLogic(hasExplanation, {
      'true': '. $explanation',
      'other': '',
    });
    return 'Card use: $label$_temp0$_temp1';
  }

  @override
  String paymentLinkUsageUnusedOfCount(int unused, int count) {
    return '$unused of $count unused';
  }

  @override
  String get paymentLinkUsageUnverified => 'Unverified';

  @override
  String get paymentLinkUsageUseDetected => 'Use detected';

  @override
  String paymentLinkUsageUsedOfCount(int used, int count) {
    return '$used of $count used';
  }

  @override
  String get paymentLinkUsdAmountTooSmall =>
      'Amount is too small for USD input.';

  @override
  String get paymentLinkUsdFetchingPrice => 'Fetching USD price…';

  @override
  String get paymentLinkUsdPriceUnavailable => 'USD price unavailable';

  @override
  String paymentLinkUseMaxCurrencySemantic(String amount, String currency) {
    return 'Use max: $amount $currency';
  }

  @override
  String paymentLinkUseMaxSemantic(String amount) {
    return 'Use max: $amount';
  }

  @override
  String get paymentLinkUsedSectionLabel => 'Used';

  @override
  String get paymentLinkViewCardAction => 'View card';

  @override
  String paymentLinkWaitToClaim(int minutes, String seconds) {
    return 'Wait $minutes:$seconds to claim';
  }

  @override
  String get paymentLinkWaitToClaimSample => 'Wait 3:45 to claim';

  @override
  String paymentLinkWaitToGetLink(int minutes, String seconds) {
    return 'Wait $minutes:$seconds to get the link';
  }

  @override
  String get paymentLinkWaitingDescription => 'This may take a little while.';

  @override
  String get paymentLinkWaitingStatusLabel => 'Wait 1:15 to get the link';

  @override
  String get paymentLinkWalletSaveRecoveryFailed =>
      'Couldn’t finish saving your wallet. Try again.';

  @override
  String get paymentUriExpired =>
      'That request link timed out. Open it again to pay.';

  @override
  String get paymentUriMalformed =>
      'This request link isn\'t valid. Ask the sender for a new one.';

  @override
  String get paymentUriMigrationSendGate =>
      'Finish your Ironwood migration before opening request links.';

  @override
  String get paymentUriNoWallet =>
      'Set up or import a wallet before opening request links.';

  @override
  String get paymentUriOnboarding =>
      'Finish setting up your wallet before opening request links.';

  @override
  String get paymentUriReplaced =>
      'Only the newest request link was kept. Open the earlier one again to pay it.';

  @override
  String get paymentUriUnavailable =>
      'Vizor couldn\'t open this request link. Open it again once your wallet has loaded.';

  @override
  String get paymentUriUnsupported =>
      'This request link uses a feature Vizor doesn\'t support yet.';

  @override
  String get pirDiscoveryRequestTooltip =>
      'The recipient can find this payment using private information retrieval (PIR).';

  @override
  String get pirDiscoveryTooltip =>
      'This wallet found this payment using private information retrieval (PIR).';

  @override
  String poolMigrationBannerTitle(String amount, String from) {
    return 'Migrate $amount from $from';
  }

  @override
  String poolMigrationBlockedTitle(String amount, String from) {
    return 'Can\'t move $amount from $from';
  }

  @override
  String poolMigrationNothing(String from) {
    return 'There\'s nothing to migrate from $from right now.';
  }

  @override
  String poolMigrationPublicBodyMany(String count) {
    return 'The amounts and times of $count transactions are visible on the blockchain and may be linked to your wallet.';
  }

  @override
  String poolMigrationPublicNote(String amount, String pool) {
    return '$amount leaves the $pool pool, so that amount is public.';
  }

  @override
  String get poolMigrationQueued =>
      'Not confirmed yet. Vizor will keep trying.';

  @override
  String poolMigrationRecoveryBlocks(int count) {
    return 'Preparing funds. Processed $count blocks.';
  }

  @override
  String get poolMigrationRecoveryChecking => 'Checking recovery data…';

  @override
  String get poolMigrationRecoveryUnavailable =>
      'Couldn’t verify recovery data. Try again or choose another server.';

  @override
  String poolMigrationRefused(String from) {
    return '$from withdrawals look paused.';
  }

  @override
  String poolMigrationRetryTitle(String amount, String from) {
    return 'Retry $amount from $from';
  }

  @override
  String get poolQuantumSafe => 'Post-quantum';

  @override
  String get poolShielded => 'Shielded';

  @override
  String get poolTransparent => 'Transparent';

  @override
  String get postQuantumAvailable => 'Available';

  @override
  String get postQuantumCheckingFee => 'Checking the fee…';

  @override
  String get postQuantumConfirm => 'Confirm';

  @override
  String get postQuantumDepositFailed => 'Deposit failed';

  @override
  String get postQuantumDepositFrom => 'Deposit from';

  @override
  String get postQuantumDeposited => 'Deposited to\npost-quantum vault';

  @override
  String get postQuantumEntireBalance => 'Entire balance';

  @override
  String get postQuantumFeeShortfall => 'Not enough ZEC for the fee.';

  @override
  String get postQuantumFeeUnavailable => 'Couldn’t estimate the fee.';

  @override
  String get postQuantumFinishingSync => 'Finishing sync…';

  @override
  String postQuantumFromPool(String pool) {
    return 'From $pool';
  }

  @override
  String get postQuantumGetStarted => 'Get Started';

  @override
  String get postQuantumLive => 'Post-quantum vault is live';

  @override
  String get postQuantumLiveBody => 'Your Zcash, quantum-resistant';

  @override
  String get postQuantumNav => 'Post-quantum';

  @override
  String get postQuantumOpen => 'Open vault';

  @override
  String get postQuantumOpenShort => 'Open';

  @override
  String get postQuantumPrivateQueriesBody =>
      'Until then, you can’t move funds in or out of the vault while Private queries is on. To move now, turn off Private queries in Settings for a moment.';

  @override
  String get postQuantumPrivateQueriesComing => 'Coming soon';

  @override
  String get postQuantumPrivateQueriesSettings => 'Open settings';

  @override
  String get postQuantumPrivateQueriesTitle =>
      'Private queries for the vault are coming';

  @override
  String get postQuantumProtected => 'Protected by Bonsai keys';

  @override
  String get postQuantumProtectedTitle => 'Protected against quantum computers';

  @override
  String postQuantumSignerLimit(String amount) {
    return 'Up to $amount at once.';
  }

  @override
  String postQuantumToPool(String pool) {
    return 'To $pool';
  }

  @override
  String get postQuantumTransactionTooLarge =>
      'Too large. Try a smaller amount.';

  @override
  String get postQuantumUpgrade => 'Zcash Bonsai Update';

  @override
  String get postQuantumUseAmount => 'Use';

  @override
  String get postQuantumVisible =>
      'Assets in the post-quantum vault are not shielded, and are visible onchain';

  @override
  String get postQuantumWithdrawFailed => 'Withdrawal failed';

  @override
  String get postQuantumWithdrawMobileTitle => 'Withdraw from post-quantum';

  @override
  String get postQuantumWithdrawTitle => 'Withdraw from post-quantum vault';

  @override
  String get postQuantumWithdrawn => 'Withdrawn from\npost-quantum vault';

  @override
  String get privacyBalanceHiddenSaveFailed =>
      'Balance hidden, but the setting couldn\'t be saved.';

  @override
  String get privacyBalanceShowFailed =>
      'Couldn\'t show your balance. Try again.';

  @override
  String get privateQueriesOptOutUnfinished =>
      'Turning off Private queries didn\'t finish. Turn it off again in Settings to use transparent funds.';

  @override
  String get profilePictureChange => 'Change profile picture';

  @override
  String profilePictureName(String id) {
    String _temp0 = intl.Intl.selectLogic(id, {
      'p01': 'Knight',
      'p02': 'Viking',
      'p03': 'Samurai',
      'p04': 'Monarch',
      'p05': 'Iron helm',
      'p06': 'Ronin',
      'p07': 'Skull knight',
      'p08': 'Seer',
      'p09': 'Berserker',
      'p10': 'Rogue',
      'p11': 'Mage',
      'p12': 'Masked cat',
      'p13': 'Warden',
      'p14': 'Bronze helm',
      'p15': 'Fish knight',
      'other': '',
    });
    return '$_temp0';
  }

  @override
  String get profilePictureSelect => 'Select profile picture';

  @override
  String get profilePictureUpdateFailed => 'Couldn\'t update profile picture.';

  @override
  String get quantumSafeBeforeFeeBody =>
      'Sending from the post-quantum vault later costs more, especially when combining multiple deposits.';

  @override
  String get quantumSafeBeforeFeeTitle =>
      'Higher fees due to bigger transactions';

  @override
  String get quantumSafeBeforePublicBody =>
      'Amounts and payments on a post-quantum address are visible to anyone, forever.';

  @override
  String get quantumSafeBeforePublicTitle => 'Your funds become public';

  @override
  String get quantumSafeBeforeTitle => 'Before you deposit';

  @override
  String get quantumSafeBeforeUnderstand =>
      'I understand that my funds will be visible to everyone, and that withdrawing assets from a post-quantum vault will be more costly.';

  @override
  String get quantumSafeMoveInFailed => 'Couldn’t prepare the move.';

  @override
  String get quantumSafeMoveInSyncing =>
      'Finishing sync… You can move funds when it\'s done.';

  @override
  String get quantumSafeMoveInTitle => 'Deposit to post-quantum vault';

  @override
  String get quantumSafeStorageHowItWorks => 'How it works?';

  @override
  String get quantumSafeStorageMoveIn => 'Deposit';

  @override
  String get quantumSafeStorageMoveOut => 'Withdraw';

  @override
  String get quantumSafeStorageTitle => 'Post-quantum vault';

  @override
  String get quantumSafeStorageUnavailable =>
      'The post-quantum vault isn\'t available for this account.';

  @override
  String quantumVaultBalanceTooltip(String available, String confirming) {
    return 'Available: $available · Confirming: $confirming';
  }

  @override
  String get quantumVaultBeforeWalletsBody =>
      'Some wallets and exchanges may not support post-quantum addresses.';

  @override
  String get quantumVaultBeforeWalletsTitle =>
      'Some wallets may not support it yet';

  @override
  String get quantumVaultCoins => 'Coins';

  @override
  String get quantumVaultConfirmMove => 'Confirm & deposit';

  @override
  String get quantumVaultConfirmMoveOut => 'Confirm & withdraw';

  @override
  String get quantumVaultDoneNotice => 'Spendable after about 1 confirmation.';

  @override
  String get quantumVaultDoneTitle => 'Moved to your post-quantum vault';

  @override
  String get quantumVaultEmptyBody =>
      'Holds your ZEC under hash-based keys designed to resist future quantum attacks.';

  @override
  String get quantumVaultEmptyProtected =>
      'Built as secure, temporary storage so you can move your ZEC into a full post-quantum pool once it’s live.';

  @override
  String get quantumVaultEmptyPublic => 'Funds here are public.';

  @override
  String get quantumVaultEmptyTitle => 'What’s a post-quantum vault?';

  @override
  String get quantumVaultFromShielded => 'From shielded';

  @override
  String get quantumVaultFromTransparent => 'From transparent';

  @override
  String quantumVaultInThisAccount(String address) {
    return 'In this account · $address';
  }

  @override
  String get quantumVaultMoveFrom => 'Move from';

  @override
  String get quantumVaultMoveOutTitle => 'Review withdraw';

  @override
  String get quantumVaultProgressTitle => 'Moving your funds';

  @override
  String get quantumVaultReceiveNote =>
      'ZEC sent to this address lands in your post-quantum vault, not your shielded balance.';

  @override
  String get quantumVaultReviewNote =>
      'This can\'t be undone. Moving back to shielded later costs a higher fee.';

  @override
  String get quantumVaultReviewTitle => 'Review deposit';

  @override
  String get quantumVaultTransactions => 'Transactions';

  @override
  String get quantumVaultYouReceive => 'You\'ll receive';

  @override
  String get receiveAboutAddressType => 'About this address type';

  @override
  String receiveAboutPoolAddresses(String pool) {
    return 'About $pool address';
  }

  @override
  String get receiveAboutPostQuantumVault => 'About post-quantum vault';

  @override
  String get receiveAddressCouldNotLoad =>
      'Address couldn\'t be loaded. Try again.';

  @override
  String get receiveAddressLoadFailed =>
      'We couldn\'t load your address. Try again in a moment.';

  @override
  String get receiveBonsaiTransparent => 'Post-quantum';

  @override
  String get receiveCopyPostQuantumAddress => 'Copy post-quantum address';

  @override
  String get receiveVerifyPqAddress => 'Verify PQ Address';

  @override
  String get receiveCopyPqAddress => 'Copy PQ Address';

  @override
  String get receiveCopyTransparentAddress => 'Copy transparent address';

  @override
  String get receiveGenerateNewShieldedAddress =>
      'Generate new shielded address';

  @override
  String get receiveHardwareApprove => 'Approve on Ledger';

  @override
  String get receiveHardwareApproveBluetooth =>
      'Select your Ledger if prompted, then approve sharing your public key.';

  @override
  String get receiveHardwareApproveDesktop =>
      'Review and approve the public key request on your Ledger.';

  @override
  String get receiveHardwareBluetooth => 'Turn on Bluetooth';

  @override
  String get receiveHardwareBluetoothBody =>
      'Enable Bluetooth on your phone and Ledger, then unlock your Ledger.';

  @override
  String get receiveHardwareConnect => 'Connect your Ledger';

  @override
  String get receiveHardwareConnectBody =>
      'Unlock your Ledger and plug it in via USB or turn on Bluetooth.';

  @override
  String get receiveHardwareErrorTitle => 'Couldn\'t load your address';

  @override
  String get receiveHardwareHelpDone => 'Got it';

  @override
  String receiveHardwareHelpTitle(String device) {
    return 'Share your $device public key';
  }

  @override
  String get receiveHardwarePrepare => 'Prepare your address';

  @override
  String receiveHardwarePrepareDesktop(String appName, String action) {
    return 'Open $appName on your Ledger, then click $action in Vizor.';
  }

  @override
  String receiveHardwarePrepareMac(String appName, String action) {
    return 'Open $appName on your Ledger. In Vizor, click $action and choose USB or Bluetooth.';
  }

  @override
  String receiveHardwarePrepareMobile(String appName, String action) {
    return 'Open $appName on your Ledger, then tap $action in Vizor.';
  }

  @override
  String get receiveHardwareRetryHint => 'Try again in a moment.';

  @override
  String get receiveHardwareScanReply => 'Scan with Vizor';

  @override
  String receiveHardwareScanReplyDesktop(String action) {
    return 'Click $action, then scan the QR code on your Keystone.';
  }

  @override
  String receiveHardwareScanReplyMobile(String action) {
    return 'Tap $action, then scan the QR code on your Keystone.';
  }

  @override
  String get receiveHardwareScanRequest => 'Scan with Keystone';

  @override
  String get receiveHardwareScanRequestBody =>
      'Use your Keystone camera to scan the QR code in Vizor.';

  @override
  String get receiveHardwareStart => 'Start in Vizor';

  @override
  String receiveHardwareStartDesktop(String action) {
    return 'Click $action on the Receive screen.';
  }

  @override
  String receiveHardwareStartMobile(String action) {
    return 'Tap $action on the Receive screen.';
  }

  @override
  String get receiveHardwareUsb => 'Connect via USB';

  @override
  String get receiveHardwareUsbBody =>
      'Connect your Ledger to your computer via USB and unlock it.';

  @override
  String get receiveInfoShieldedDiversified =>
      'Each new address is a diversified address derived from the same key. They all receive to the same wallet.';

  @override
  String get receiveInfoShieldedHiddenDesktop =>
      'Tx details - sender, receiver, and amount - are encrypted on-chain & hidden.';

  @override
  String get receiveInfoShieldedHiddenMobile =>
      'Tx details — sender, receiver, and amount — are encrypted on-chain & hidden.';

  @override
  String get receiveInfoShieldedRenewClick =>
      'A new Zcash shielded address is generated only when you click the renew button.';

  @override
  String get receiveInfoShieldedRenewTap =>
      'A new Zcash shielded address is generated only when you tap the renew button.';

  @override
  String get receiveInfoShieldedSubtitle => 'Strong privacy by default.';

  @override
  String get receiveInfoTransparentExchanges =>
      'Commonly used by exchanges that require transparency or regulatory clarity. Also the default for compatibility across many wallets.';

  @override
  String get receiveInfoTransparentPublicDesktop =>
      'All tx details - sender, receiver, and amount - are publicly visible on-chain.';

  @override
  String get receiveInfoTransparentPublicMobile =>
      'All tx details — sender, receiver, and amount — are publicly visible on-chain.';

  @override
  String get receiveInfoTransparentRotates =>
      'After this address receives ZEC and Vizor syncs, your next transparent address will automatically change. Previous addresses still belong to this wallet.';

  @override
  String receiveInfoTransparentShieldFirst(String ticker) {
    return 'After receiving $ticker to your transparent address, Vizor will guide you to shield the balance. Otherwise, you won\'t be able to send it.';
  }

  @override
  String get receiveInfoTransparentSubtitle => 'Publicly visible';

  @override
  String get receiveLegacy => 'Legacy';

  @override
  String get receivePostQuantumPrivateQueriesBody =>
      'Until then, this address can’t be shown while Private queries is on.';

  @override
  String get receivePostQuantumPrivateQueriesTitle =>
      'Private queries for post-quantum addresses are coming';

  @override
  String get receivePrepareAddress => 'Prepare address';

  @override
  String get receivePrepareLedgerBody =>
      'Share your Ledger public key to see your vault address.';

  @override
  String get receiveQrSaveFailed =>
      'We couldn\'t save the QR image. Try another folder, or copy the request link instead.';

  @override
  String receiveQrSaved(String folder) {
    return 'QR image saved to $folder';
  }

  @override
  String get receiveQrUnavailable => 'QR unavailable';

  @override
  String get receiveQuantumSafeLanding =>
      'ZEC sent to this address lands in your post-quantum vault.';

  @override
  String get receiveRenewAddressError =>
      'We couldn\'t refresh your shielded address. Try again, or use your current one.';

  @override
  String get receiveRequestAmountDecimalsError => 'Enter up to 8 decimals';

  @override
  String get receiveRequestAmountFormatError => 'Enter an amount like 0.5';

  @override
  String get receiveRequestAmountSupplyError => 'Amount exceeds the ZEC supply';

  @override
  String receiveRequestButton(String ticker) {
    return 'Request $ticker';
  }

  @override
  String get receiveRequestCloseRequest => 'Close request';

  @override
  String get receiveRequestCopyFailed =>
      'Couldn\'t copy the request link. Try sharing it instead.';

  @override
  String get receiveRequestCopyRequestLink => 'Copy request link';

  @override
  String get receiveRequestCreate => 'Create request';

  @override
  String get receiveRequestEnterZec => 'Enter amount in ZEC';

  @override
  String get receiveRequestLinkCopied => 'Request link copied';

  @override
  String get receiveRequestMessageHelp =>
      'Shielded addresses only — anyone with this link can read it.';

  @override
  String get receiveRequestMessageHint =>
      'Anyone you send the link to can read this';

  @override
  String receiveRequestPoolZec(String pool, String ticker) {
    return 'Request $pool $ticker';
  }

  @override
  String get receiveRequestSaveQr => 'Save QR image';

  @override
  String get receiveRequestShare => 'Share request';

  @override
  String get receiveRequestShareFailed =>
      'Couldn\'t share this request. Copy the link instead.';

  @override
  String get receiveRequestZecButton => 'Request ZEC';

  @override
  String get receiveShareFailed =>
      'Couldn\'t share this address. Copy it instead.';

  @override
  String receiveSharePoolAddress(String pool) {
    return 'Share $pool address';
  }

  @override
  String get receiveSharePostQuantumAddress => 'Share post-quantum address';

  @override
  String get receiveShareShieldedAddress => 'Share shielded address';

  @override
  String get receiveShareTransparentAddress => 'Share transparent address';

  @override
  String get receiveShieldedAddressLoadFailed =>
      'Couldn’t load your shielded address. Try again in a moment.';

  @override
  String get receiveSyncingAddress => 'Syncing your address…';

  @override
  String receiveTitle(String ticker) {
    return 'Receive $ticker';
  }

  @override
  String get receiveTransparentAddressLoadFailed =>
      'Couldn’t load your transparent address. Try again in a moment.';

  @override
  String get receiveVaultInstructions =>
      'In Vizor Vault, tap Connect Vizor Wallet, select Shielded + Quantum-Safe keys, then tap Show QR.';

  @override
  String get receiveVaultKeyBody =>
      'Vizor needs a public key from Vizor Vault to show your vault address.';

  @override
  String get receiveVaultKeyScan => 'Scan account QR';

  @override
  String get receiveVaultKeyTitle => 'Set up your address';

  @override
  String get receiveVaultOpenCamera => 'Open camera';

  @override
  String get receiveVaultRequestTitle => 'Share a public key';

  @override
  String get receiveVaultScanWithVizor => 'Scan with Vizor';

  @override
  String get receiveVaultShareKeys => 'Share public key';

  @override
  String get receiveVaultShowQr => 'Show QR in Vizor Vault';

  @override
  String saplingMigrationBody(String amount) {
    return 'Your $amount is currently in Sapling. The pool no longer takes new funds, and withdrawals may be paused soon, so your balance leaves it out. You\'ll review the migration plan before any funds move.';
  }

  @override
  String get saplingMigrationTagline =>
      'Move to Ironwood to keep using your funds.';

  @override
  String get saplingMigrationTitle => 'The Sapling pool is closing';

  @override
  String saplingMigrationVaultBody(String amount) {
    return 'Your $amount is currently in Sapling. It can now move only to your post-quantum vault, where amounts and payments are visible to anyone. It won\'t show there while Private queries is on. From the vault, you can move it to your shielded balance.';
  }

  @override
  String saplingMigrationVaultSubmitted(String amount) {
    return '$amount is on its way to your post-quantum vault.';
  }

  @override
  String get saplingMigrationVaultTagline =>
      'Move your funds to your post-quantum vault.';

  @override
  String get secretPassphraseCopy => 'Copy secret passphrase';

  @override
  String get secretPassphraseTitle => 'Secret Passphrase';

  @override
  String get sendAddMemo => 'Add a memo';

  @override
  String get sendAddressTypeTex => 'TEX address';

  @override
  String get sendAddressValidationFailed => 'Address validation failed';

  @override
  String get sendAmountCtaEnterAmount => 'Enter amount to continue';

  @override
  String get sendAvailableChangeRow => 'Finishing your last payment';

  @override
  String get sendAvailableFootnote =>
      'Funds are available after a few network confirmations.';

  @override
  String get sendAvailableReceivedRow => 'Just received';

  @override
  String get sendAvailableReservedDetail => 'Pending transaction';

  @override
  String get sendAvailableReservedFootnote =>
      'Reserved funds unlock automatically if the transaction does not go through.';

  @override
  String get sendAvailableReservedRow => 'Reserved';

  @override
  String get sendAvailableTitle => 'Available now';

  @override
  String get sendBroadcastCancelledBeforeParams =>
      'Sending was cancelled before proving parameters were downloaded.';

  @override
  String get sendBroadcastDependentIncomplete =>
      'The first transaction was accepted, but the dependent transaction did not complete. Check Activity before sending again.';

  @override
  String get sendBroadcastFirstUnknown =>
      'The first transaction is stored locally and may have reached the network, but confirmation timed out. Check Activity before sending again.';

  @override
  String get sendBroadcastHardwareExpired =>
      'The hardware signing request expired before broadcast. Return to your wallet, wait for sync, then review the payment and try again.';

  @override
  String get sendBroadcastIncomplete =>
      'The transaction broadcast did not complete. Check Activity before sending again.';

  @override
  String get sendBroadcastLedgerFirstUnknown =>
      'The first transaction may have reached the network, but confirmation timed out. Check Activity before sending again.';

  @override
  String get sendBroadcastLedgerNotStored =>
      'The transaction reached the network, but Vizor could not store it locally. Do not send again until sync or an explorer confirms the latest status.';

  @override
  String get sendBroadcastLedgerRejected =>
      'Transaction was rejected by the network. Please try again later.';

  @override
  String get sendBroadcastLocalRetry =>
      'Transaction was created locally but could not be broadcast. It will retry automatically when the network is available. Do not send again unless this transaction expires.';

  @override
  String get sendBroadcastMnemonicMissing =>
      'Mnemonic not found for the proposal account.';

  @override
  String get sendBroadcastPartial =>
      'Some transactions were broadcast and the rest will retry automatically. Check activity before sending again.';

  @override
  String get sendBroadcastProofParamsRequired =>
      'Proof parameters are required to retry this signed transaction.';

  @override
  String get sendBroadcastRejectedLocal =>
      'Transaction was created locally but didn\'t reach the network. The wallet will keep retrying until it expires. Don\'t send again unless this one expires.';

  @override
  String get sendBroadcastTrackingFailed =>
      'The transaction reached the network, but local tracking failed. Check Activity or an explorer before sending again.';

  @override
  String get sendCalculatingMax => 'Calculating max amount';

  @override
  String get sendChangeRecipient => 'Change recipient';

  @override
  String get sendConsolidateAction => 'Consolidate notes';

  @override
  String get sendConsolidateBackToSend => 'Back to send';

  @override
  String sendConsolidateConfirmGuidance(int confirmations) {
    return 'Wait for $confirmations confirmations before spending the consolidated funds.';
  }

  @override
  String get sendConsolidateCtaFirst => 'Consolidate notes first';

  @override
  String get sendConsolidateDestinationLabel => 'Destination';

  @override
  String get sendConsolidateDoNotClose =>
      'Do not close Vizor while consolidation is running.';

  @override
  String sendConsolidateDoneCapReached(
    int notesCount,
    int txCount,
    int confirmations,
  ) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    String _temp1 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    return 'Consolidated $_temp0 in $_temp1, reaching the per-run limit. Wait for $confirmations confirmations, then consolidate the remaining notes.';
  }

  @override
  String get sendConsolidateDoneForNow => 'Done for now';

  @override
  String sendConsolidateDoneMoreAfterConfirmation(
    int notesCount,
    int txCount,
    int confirmations,
  ) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    String _temp1 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    return 'Consolidated $_temp0 in $_temp1. Wait for $confirmations confirmations, then consolidate the remaining notes before sending.';
  }

  @override
  String get sendConsolidateDoneNoneNeeded =>
      'No notes needed consolidation. Review and send your payment.';

  @override
  String sendConsolidateDonePendingBroadcast(int notesCount, int txCount) {
    String _temp0 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    String _temp1 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    return 'Created $_temp0 for $_temp1. Consolidation paused while the last transaction is pending.';
  }

  @override
  String get sendConsolidateDonePendingBroadcastUnknown =>
      'A consolidation broadcast could not be confirmed. Consolidation paused so no further transactions are queued.';

  @override
  String sendConsolidateDoneStoppedEarly(
    int notesCount,
    int txCount,
    int confirmations,
  ) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    String _temp1 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    return 'Stopped after consolidating $_temp0 in $_temp1. Wait for $confirmations confirmations before sending, or consolidate the remaining notes.';
  }

  @override
  String get sendConsolidateDoneStorageFailed =>
      'The consolidation transactions were sent, but this wallet couldn’t save them. Do not send them again. Wait for your wallet to sync.';

  @override
  String get sendConsolidateDoneStorageUncertain =>
      'This wallet couldn’t save all consolidation transactions. Some may already be on the network. Do not send them again. Wait for your wallet to sync.';

  @override
  String sendConsolidateDoneSuccess(
    int notesCount,
    int txCount,
    int confirmations,
  ) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    String _temp1 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    return 'Consolidated $_temp0 in $_temp1. Wait for $confirmations confirmations, then review and send your payment.';
  }

  @override
  String get sendConsolidateErrorGeneric =>
      'Note consolidation failed. Try again.';

  @override
  String get sendConsolidateErrorHardwareUnavailable =>
      'Hardware signing is unavailable here. Open Send to sign a consolidation batch.';

  @override
  String get sendConsolidateErrorKeysUnavailable =>
      'Wallet keys are unavailable. Unlock your wallet and try again.';

  @override
  String get sendConsolidateErrorKeystoneExpired =>
      'This signing request expired. Start consolidation again.';

  @override
  String get sendConsolidateErrorKeystoneSignature =>
      'Couldn\'t verify the Keystone signature. Please try again.';

  @override
  String get sendConsolidateErrorNoEligibleNotes =>
      'No eligible notes are left to consolidate right now.';

  @override
  String get sendConsolidateGotIt => 'Got it';

  @override
  String get sendConsolidateHardwareGuidance =>
      'Your hardware wallet signs one transaction at a time.';

  @override
  String get sendConsolidateHardwarePendingNotice =>
      'Consolidation transaction sent, but broadcast confirmation is still pending. Check Activity before continuing.';

  @override
  String get sendConsolidateIntroBody =>
      'This payment requires spending more notes at once than one transaction allows. Consolidate your notes first, then return to send.';

  @override
  String get sendConsolidateIntroTooLargeBody =>
      'This payment cannot fit in one transaction, and there are no notes that can be consolidated first. Send a smaller amount in separate payments instead.';

  @override
  String get sendConsolidateKeystoneFailedSubtitle =>
      'Unable to complete Keystone signing';

  @override
  String get sendConsolidateKeystoneGuidance =>
      'Keystone can sign multiple consolidation transactions in one QR scan.';

  @override
  String get sendConsolidateKeystoneMobileDescription =>
      'Scan with Keystone to approve this consolidation batch.';

  @override
  String get sendConsolidateKeystonePreparingInstruction =>
      'Preparing QR code for Keystone...';

  @override
  String get sendConsolidateKeystonePreparingSubtitle =>
      'Preparing Keystone batch request...';

  @override
  String get sendConsolidateKeystoneScanSignature => 'Scan signature';

  @override
  String sendConsolidateKeystoneSignInstruction(int txCount) {
    String _temp0 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other:
          'Scan with Keystone to approve all $txCount transactions in one batch.',
      one: 'Scan with Keystone to approve 1 consolidation transaction.',
    );
    return '$_temp0';
  }

  @override
  String sendConsolidateKeystoneSignSubtitle(int notesCount, String fee) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    return '$_temp0 · $fee fee';
  }

  @override
  String sendConsolidateKeystoneSignTitle(int txCount) {
    String _temp0 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: 'Sign $txCount consolidation transactions',
      one: 'Sign 1 consolidation transaction',
    );
    return '$_temp0';
  }

  @override
  String get sendConsolidateKeystoneSubmittingInstruction =>
      'Do not close Vizor while transactions are being submitted.';

  @override
  String get sendConsolidateKeystoneSubmittingSubtitle =>
      'Submitting signed consolidation transactions...';

  @override
  String get sendConsolidateLedgerGuidance =>
      'Your Ledger signs one transaction at a time.';

  @override
  String get sendConsolidateNoEligibleGuidance =>
      'No notes are eligible to consolidate right now. Try a smaller amount or wait for pending transactions to confirm.';

  @override
  String get sendConsolidateNu9After => 'After consolidation';

  @override
  String get sendConsolidateNu9Changed =>
      'This plan is no longer available. Check Home for an updated suggestion.';

  @override
  String sendConsolidateNu9Combine(int inputs, int outputs) {
    String _temp0 = intl.Intl.pluralLogic(
      outputs,
      locale: localeName,
      other: '$outputs larger notes',
      one: '1 larger note',
    );
    return 'Combine $inputs notes into $_temp0.';
  }

  @override
  String sendConsolidateNu9Count(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count notes',
      one: '1 note',
    );
    return '$_temp0';
  }

  @override
  String get sendConsolidateNu9Fee => 'Estimated total fee';

  @override
  String get sendConsolidateNu9Intro =>
      'Consolidation is optional. You’ll still need to switch keys after NU9.';

  @override
  String get sendConsolidateNu9Keystone => 'View Keystone signing request';

  @override
  String sendConsolidateNu9Ledger(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Approve $count transactions on Ledger, one at a time.',
      one: 'Approve 1 transaction on Ledger.',
    );
    return '$_temp0';
  }

  @override
  String get sendConsolidateNu9LedgerHelp =>
      'Approve on Ledger to submit this transaction.';

  @override
  String sendConsolidateNu9LedgerIndex(int current, int total) {
    return 'Review Ledger transaction $current of $total';
  }

  @override
  String get sendConsolidateNu9LedgerReview => 'Review Ledger transaction';

  @override
  String get sendConsolidateNu9Next => 'Sign next transaction';

  @override
  String get sendConsolidateNu9Notes => 'Notes to combine';

  @override
  String get sendConsolidateNu9Now => 'Now';

  @override
  String sendConsolidateNu9Progress(int completed, int total) {
    String _temp0 = intl.Intl.pluralLogic(
      total,
      locale: localeName,
      other: 'Sent $completed of $total transactions.',
      one: 'Sent 1 transaction.',
    );
    return '$_temp0';
  }

  @override
  String sendConsolidateNu9SignIndex(int current, int total) {
    return 'Sign transaction $current of $total';
  }

  @override
  String get sendConsolidateNu9SignSend => 'Sign and send';

  @override
  String get sendConsolidateNu9Stop => 'Stop for now';

  @override
  String sendConsolidateNu9Submitted(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count consolidation transactions submitted.',
      one: '1 consolidation transaction submitted.',
    );
    return '$_temp0';
  }

  @override
  String get sendConsolidateNu9TransactionFee => 'Transaction fee';

  @override
  String get sendConsolidateNu9Uncertain =>
      'The last transaction may have been sent. Check Activity before starting another consolidation.';

  @override
  String get sendConsolidateNu9Updated =>
      'Your consolidation plan has changed. Review the updated details before signing.';

  @override
  String sendConsolidateNu9Vault(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'Scan and approve $count transactions one at a time with Vizor Vault.',
      one: 'Scan and approve 1 transaction with Vizor Vault.',
    );
    return '$_temp0';
  }

  @override
  String get sendConsolidateNu9VaultHelp =>
      'Sign with Vizor Vault, then scan the signature in Vizor to submit.';

  @override
  String get sendConsolidateNu9VaultRequest =>
      'View Vizor Vault signing request';

  @override
  String get sendConsolidateNu9VaultReview => 'Review Vizor Vault transaction';

  @override
  String sendConsolidateNu9Wait(int confirmations) {
    return 'Your combined ZEC becomes spendable after $confirmations confirmations.';
  }

  @override
  String sendConsolidatePartialErrorGuidance(int confirmations) {
    return 'Completed transactions remain valid and need $confirmations confirmations before spending.';
  }

  @override
  String sendConsolidatePartialErrorSummary(int notesCount, int txCount) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    String _temp1 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    return 'Consolidated $_temp0 in $_temp1 before an error occurred.';
  }

  @override
  String get sendConsolidatePendingGuidance =>
      'The wallet will retry automatically. Check Activity before starting another consolidation.';

  @override
  String sendConsolidateProgressBatch(int current, int total) {
    return 'Consolidating batch $current of $total...';
  }

  @override
  String sendConsolidateRoundProgressSummary(int notesCount, int txCount) {
    String _temp0 = intl.Intl.pluralLogic(
      notesCount,
      locale: localeName,
      other: '$notesCount notes',
      one: '1 note',
    );
    String _temp1 = intl.Intl.pluralLogic(
      txCount,
      locale: localeName,
      other: '$txCount transactions',
      one: '1 transaction',
    );
    return 'Consolidated $_temp0 in $_temp1 so far.';
  }

  @override
  String sendConsolidateSentWaitConfirmationsNotice(int confirmations) {
    return 'Consolidation sent. Wait for $confirmations confirmations before sending your payment.';
  }

  @override
  String sendConsolidateSentWaitMaxNotice(int confirmations) {
    return 'Consolidation sent. Wait for $confirmations confirmations before sending max.';
  }

  @override
  String get sendConsolidateSignNextBatch => 'Sign next batch';

  @override
  String get sendConsolidateStatusFailed => 'Consolidation failed';

  @override
  String get sendConsolidateStatusInProgress => 'Consolidating notes...';

  @override
  String sendConsolidateStatusMoreAfterConfirmationNotice(int confirmations) {
    return 'Wait for $confirmations confirmations, then return to Send to consolidate the remaining notes.';
  }

  @override
  String get sendConsolidateStatusMoreBatchesNotice =>
      'More consolidation batches remain. Return to Send to consolidate the next batch.';

  @override
  String get sendConsolidateStatusSent => 'Consolidation sent';

  @override
  String get sendConsolidateStop => 'Stop';

  @override
  String get sendConsolidateStopping => 'Stopping...';

  @override
  String get sendConsolidateStoppingGuidance =>
      'Stopping after the current transaction finishes...';

  @override
  String get sendConsolidateTitleInProgress => 'Consolidating notes';

  @override
  String get sendConsolidateTitleMoreNeeded => 'More consolidation needed';

  @override
  String get sendConsolidateTitlePaused => 'Consolidation paused';

  @override
  String get sendConsolidateTitleStopped => 'Consolidation stopped';

  @override
  String get sendConsolidateTitleTooLarge => 'Payment too large';

  @override
  String get sendConsolidateTitleWaitingConfirmation =>
      'Waiting for confirmation';

  @override
  String get sendConsolidateTransactionsLabel => 'Transactions';

  @override
  String get sendConsolidateVaultGuidance =>
      'Scan each transaction with Vizor Vault to approve it.';

  @override
  String get sendConsolidateYourOwnWallet => 'Your own wallet';

  @override
  String get sendContactPickerEmpty => 'No Zcash contacts';

  @override
  String get sendContactPickerTitle => 'Contacts Zcash';

  @override
  String get sendDonationAddressTitle => 'Vizor donation address';

  @override
  String get sendEnterAddressToContinue => 'Enter address to continue';

  @override
  String get sendEnterValidAddress => 'Enter a valid address';

  @override
  String get sendErrorCouldNotBeSent =>
      'Transaction couldn\'t be sent. Go back to your wallet and check the latest status.';

  @override
  String get sendErrorDonationFailed => 'Donation failed. Try again.';

  @override
  String get sendErrorExpiredBeforeSent =>
      'Transaction expired before it could be sent.';

  @override
  String get sendErrorExpiredTryAgain =>
      'Transaction expired before it could be sent. Try again.';

  @override
  String get sendErrorInsufficientShielded =>
      'Insufficient shielded balance to cover amount and fee.';

  @override
  String get sendErrorNetwork =>
      'Network error. Check your connection and try again.';

  @override
  String get sendErrorNewKeysAddress =>
      'Your new keys can\'t pay this type of address yet. Ask the recipient for a different one.';

  @override
  String get sendErrorPartiallySent =>
      'Some parts of this transaction were sent. Open Activity to see what went through before you try again.';

  @override
  String get sendErrorPqShieldedFunds =>
      'Only shielded funds can pay this address. Shield these funds first.';

  @override
  String sendErrorQuantumSafeSignerLimit(
    String device,
    String coins,
    String needed,
    String amount,
  ) {
    return 'Your $device can sign up to $coins coins in one payment. This one needs $needed. You can send up to $amount now.';
  }

  @override
  String get sendErrorRejectedTryAgain =>
      'The network rejected this transaction. Try again.';

  @override
  String get sendErrorRejectedTryLater =>
      'The network rejected this transaction. Try again later.';

  @override
  String get sendErrorSaplingRecipientClosed =>
      'Sapling addresses can’t receive new funds after the network upgrade. Ask the recipient for a unified address.';

  @override
  String get sendErrorSendFailed => 'Send failed. Try again.';

  @override
  String get sendErrorSyncFinishing =>
      'Finishing wallet sync. Try again shortly.';

  @override
  String get sendFeeAboutSemantics => 'About the transaction fee';

  @override
  String get sendFeeUnavailableTryAgain => 'Fee unavailable. Try again.';

  @override
  String get sendFeeUpdatedAfterSync =>
      'Fee updated after sync. Review and confirm again.';

  @override
  String get sendFinishingSync => 'Finishing wallet sync.';

  @override
  String get sendFundingSource => 'From';

  @override
  String get sendInsufficientBalanceIncludingFeeShielded =>
      'Insufficient shielded balance including fee';

  @override
  String get sendInsufficientBalanceIncludingFeeTex =>
      'Insufficient balance including fee';

  @override
  String get sendInsufficientBalanceSentenceShielded =>
      'Insufficient shielded balance.';

  @override
  String get sendInsufficientBalanceSentenceTex => 'Insufficient balance.';

  @override
  String get sendInsufficientBalanceShielded => 'Insufficient shielded balance';

  @override
  String get sendInsufficientBalanceTex => 'Insufficient balance';

  @override
  String get sendInsufficientBalanceToCoverFeeShielded =>
      'Insufficient shielded balance to cover fee';

  @override
  String get sendInsufficientBalanceToCoverFeeTex =>
      'Insufficient balance to cover fee';

  @override
  String sendInsufficientBalanceWithFeeShielded(String fee) {
    return 'Insufficient shielded balance (fee: $fee)';
  }

  @override
  String sendInsufficientBalanceWithFeeTex(String fee) {
    return 'Insufficient balance (fee: $fee)';
  }

  @override
  String get sendInvalidAddress => 'Invalid address';

  @override
  String get sendInvalidAmount => 'Invalid amount';

  @override
  String get sendKeystonePrepareFailedGoBack =>
      'Keystone signing could not be prepared. Go back and try again.';

  @override
  String get sendKeystonePrepareFailedReturnToSend =>
      'Keystone signing could not be prepared. Return to Send and try again.';

  @override
  String get sendKeystoneQrMismatch =>
      'This QR code does not match the current Keystone signing request.';

  @override
  String get sendKeystoneScanCameraOnly =>
      'Keystone signing uses camera QR scanning only. Connect a camera and try again.';

  @override
  String get sendKeystoneScanDecodeFailed =>
      'This QR code could not be decoded as a Keystone transaction signature.';

  @override
  String get sendKeystoneScanHoldSteady =>
      'Hold the QR code steady in front of your camera';

  @override
  String sendKeystoneScanLongReply(int minutes, String coins) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: '$minutes minutes',
      one: '1 minute',
    );
    return 'Scanning takes about $_temp0 for $coins coins. Hold your Keystone steady in front of the camera.';
  }

  @override
  String get sendKeystoneScanNow =>
      'Scan now. Signature import unlocks after proofs are ready.';

  @override
  String get sendKeystoneScanToFinish =>
      'Scan the QR code on your Keystone to finish sending';

  @override
  String sendKeystoneTexTwoApprovals(int index) {
    return 'This TEX send requires two Keystone approvals. Scan transaction $index of 2.';
  }

  @override
  String sendKeystoneTransactionOfTwo(int index) {
    return 'Transaction $index of 2';
  }

  @override
  String sendLedgerConnectAndUnlock(String instruction) {
    return 'Connect and unlock your Ledger. $instruction';
  }

  @override
  String get sendLedgerCouldNotFinishTitle => 'Could not finish transaction';

  @override
  String get sendLedgerCouldNotPrepare =>
      'Vizor could not prepare the transaction. Try again.';

  @override
  String get sendLedgerCouldNotSaveTitle => 'Could not save signed transaction';

  @override
  String get sendLedgerCouldNotVerifySaved =>
      'Vizor could not verify the saved transaction. Do not sign or send it again.';

  @override
  String get sendLedgerCreateNewTransaction => 'Create new transaction';

  @override
  String get sendLedgerExpiredMessage =>
      'This transaction can no longer be signed. Create and review a new transaction.';

  @override
  String get sendLedgerKeepOpenRetry =>
      'Keep Vizor open and try again. No new Ledger approval needed.';

  @override
  String get sendLedgerKeepOpenRetrySaving =>
      'Keep Vizor open and retry saving. No new Ledger approval needed.';

  @override
  String get sendLedgerRejectedOnDevice =>
      'The transaction was rejected on your Ledger.';

  @override
  String get sendLedgerSignaturePreservedMessage =>
      'Your Ledger signature is preserved. Retry saving without approving another transaction.';

  @override
  String get sendLedgerSignedNeedsAttentionTitle =>
      'Signed transaction needs attention';

  @override
  String get sendLedgerSigningUnavailableTitle => 'Ledger signing unavailable';

  @override
  String get sendLedgerStatusNewTransactionRequired =>
      'New transaction required';

  @override
  String get sendLedgerStatusRecoveryRequired => 'Recovery required';

  @override
  String get sendLedgerStatusSignaturePreserved => 'Signature preserved';

  @override
  String get sendLedgerStatusUnsupportedTransaction =>
      'Unsupported transaction';

  @override
  String sendLoadError(String error) {
    return 'Something went wrong. Try again in a moment.\n\nDetails: $error';
  }

  @override
  String get sendMaxButton => 'Max';

  @override
  String get sendMaxNeedsAddress => 'Enter a valid address to use Max';

  @override
  String get sendMaxUnavailable => 'Max amount unavailable';

  @override
  String get sendMemoAddShortEncrypted => 'Add short encrypted message';

  @override
  String get sendMemoClear => 'Clear memo';

  @override
  String get sendMemoCollapse => 'Collapse';

  @override
  String get sendMemoEncryptedHint => 'Encrypted, for shielded addresses only.';

  @override
  String get sendMemoRecipientOnly => 'Only the recipient can read this';

  @override
  String get sendMemoSheetAdd => 'Add Memo';

  @override
  String get sendMemoShieldedOnly =>
      'Message is only available for shielded addresses';

  @override
  String get sendMemoWhitespaceOnly => 'Whitespace only';

  @override
  String get sendMigrateOldKeysFirst => 'Upgrade your old funds first';

  @override
  String sendMigrateOldKeysFirstOrLess(String amount) {
    return 'Upgrade your old funds first. You can send up to $amount now.';
  }

  @override
  String get sendOpenContacts => 'Open contacts';

  @override
  String get sendPasteAction => 'Paste';

  @override
  String get sendPaymentRequestAmountNotSpecified => 'Amount not specified';

  @override
  String get sendPaymentRequestCheckBeforePayBody =>
      'Other apps can change the address or amount in a request link.';

  @override
  String get sendPaymentRequestCheckBeforePayTitle => 'Check before you pay';

  @override
  String get sendPaymentRequestCheckFailed => 'Couldn\'t check this request';

  @override
  String get sendPaymentRequestCheckGeneric =>
      'Couldn\'t check this request — try again or edit the details';

  @override
  String get sendPaymentRequestCheckNetwork =>
      'Couldn\'t reach the network — check your connection and try again';

  @override
  String get sendPaymentRequestCheckNoAccount =>
      'No active account — choose one, then open this link again';

  @override
  String get sendPaymentRequestCheckNoAmount =>
      'This link doesn\'t ask for a payable amount — enter one to continue';

  @override
  String get sendPaymentRequestCheckTxLimitConsolidatable =>
      'Your balance is split across too many notes for one transaction. Consolidate notes first, then try again';

  @override
  String get sendPaymentRequestCheckTxLimitTooLarge =>
      'This payment is too large to send in one transaction. Try sending a smaller amount in separate payments';

  @override
  String get sendPaymentRequestCheckUpgradeHold =>
      'Paused for the network upgrade. Try again in a few minutes.';

  @override
  String get sendPaymentRequestCheckUpgradeScheduleChanged =>
      'The network upgrade changed the migration timing. Review the plan and start again.';

  @override
  String get sendPaymentRequestClose => 'Close payment request';

  @override
  String get sendPaymentRequestConfirmWithSender =>
      'Confirm the details with the person who sent it.';

  @override
  String get sendPaymentRequestHideFullAddress => 'Hide full recipient address';

  @override
  String get sendPaymentRequestHidePaymentDetails => 'Hide payment details';

  @override
  String get sendPaymentRequestHideRequesterInfo =>
      'Hide requester information';

  @override
  String sendPaymentRequestHideRequesterInfoFor(String name) {
    return 'Hide requester information for $name';
  }

  @override
  String get sendPaymentRequestInsufficientFunds =>
      'Not enough ZEC for this amount and the network fee';

  @override
  String sendPaymentRequestInsufficientFundsWithSpendable(String spendable) {
    return 'Not enough ZEC for this amount and the network fee ($spendable available)';
  }

  @override
  String get sendPaymentRequestInvalidAddress =>
      'Recipient address doesn\'t look right';

  @override
  String get sendPaymentRequestLinkDifferentAddress =>
      'The link had a different address';

  @override
  String get sendPaymentRequestLinkDifferentAmount =>
      'The link had a different amount';

  @override
  String get sendPaymentRequestLinkDifferentDetails =>
      'The link had different details';

  @override
  String get sendPaymentRequestLinkDifferentMemo =>
      'The link had a different memo';

  @override
  String get sendPaymentRequestMatchesLink => 'Matches the link';

  @override
  String get sendPaymentRequestMemoIncluded => 'Memo included';

  @override
  String get sendPaymentRequestMemoIncludedHint =>
      'Memo included. View the transaction memo.';

  @override
  String get sendPaymentRequestNameDisclaimer =>
      'This name comes from the request. It doesn\'t confirm who owns the receiving address.';

  @override
  String get sendPaymentRequestNameSuppliedInRequest =>
      'Name supplied in the request.';

  @override
  String get sendPaymentRequestNoteFromRequester => 'Note from requester';

  @override
  String get sendPaymentRequestPaymentDetails => 'Payment details';

  @override
  String get sendPaymentRequestRecipient => 'Recipient';

  @override
  String get sendPaymentRequestReplacedNotice => 'Replaced an earlier link';

  @override
  String get sendPaymentRequestRequestFrom => 'Request from';

  @override
  String get sendPaymentRequestReviewLinkDetails => 'Review link details';

  @override
  String get sendPaymentRequestReviewPayment => 'Review payment';

  @override
  String get sendPaymentRequestScanOriginalHint =>
      'Scan the original QR code directly in Vizor.';

  @override
  String get sendPaymentRequestShowFullAddress => 'Show full recipient address';

  @override
  String get sendPaymentRequestShowRequesterInfo =>
      'Show requester information';

  @override
  String sendPaymentRequestShowRequesterInfoFor(String name) {
    return 'Show requester information for $name';
  }

  @override
  String get sendPaymentRequestSyncStalled =>
      'Still syncing — check again when the wallet is up to date';

  @override
  String get sendPaymentRequestSyncing =>
      'Wallet is still syncing — this will update when it finishes';

  @override
  String get sendPaymentRequestTransactionMemo => 'Transaction memo';

  @override
  String sendPaymentRequestUnavailableLabel(String label) {
    return '$label, unavailable';
  }

  @override
  String sendPaymentRequestUnavailableWithReason(String label, String reason) {
    return '$label, unavailable. $reason';
  }

  @override
  String get sendPaymentRequestUsingQrInstead =>
      'Using the QR instead — the link may have been changed.';

  @override
  String get sendPaymentRequestViewNote => 'View note';

  @override
  String get sendPaymentRequestYourAccount => 'Your account';

  @override
  String get sendPostQuantumUnavailable =>
      'Post-quantum transfers are unavailable.';

  @override
  String get sendQrScannerOpenFailed =>
      'Couldn\'t open the QR scanner. Try again.';

  @override
  String get sendQuantumSafeInsufficient => 'Insufficient post-quantum balance';

  @override
  String get sendQuantumSafeIronwoodRequired =>
      'Choose a unified address with an Ironwood receiver to send Quantum-Safe funds.';

  @override
  String get sendQuantumSafeLedgerInsufficient =>
      'Not enough spendable Quantum-Safe funds.';

  @override
  String get sendQuantumSafeLedgerUpdate =>
      'Update the Zcash Test app on your Ledger to a build that supports Ironwood shielding.';

  @override
  String get sendQuantumSafeMemoUnsupported =>
      'Messages aren’t supported for this post-quantum transfer.';

  @override
  String get sendRecentsSection => 'Recents';

  @override
  String get sendRecipientHint => 'Address or request link';

  @override
  String get sendRecipientLabel => 'Send to';

  @override
  String sendRecipientOwnAccountName(String name) {
    return '$name (you)';
  }

  @override
  String get sendRecipientSaplingClosed =>
      'Sapling addresses can\'t receive new funds';

  @override
  String get sendRecipientUnreadableRequestLink =>
      'This request link couldn\'t be read';

  @override
  String get sendRecipientWrongNetwork =>
      'This address is for a different Zcash network';

  @override
  String get sendRequestScanCheckFailed =>
      'Couldn\'t check this QR code. Try again.';

  @override
  String get sendRequestScanInvalidAddress =>
      'This QR code isn\'t a valid Zcash address.';

  @override
  String get sendRequestScanInvalidRequest =>
      'This QR code doesn\'t contain a valid payment request.';

  @override
  String get sendRequestScanNotRequest =>
      'This QR code isn\'t a Zcash address or payment request.';

  @override
  String get sendRequestScanPermission =>
      'A camera is required to scan the payment request QR code.\nYou can change camera access in settings at any time.';

  @override
  String get sendRequestScanSubtitle =>
      'Show the requester’s original QR code to your camera';

  @override
  String get sendRequestScanTipOriginal =>
      'Open the requester’s original QR code full screen on another device.';

  @override
  String get sendRequestScanUnavailable =>
      'Connect a camera, or go back and review the link details.';

  @override
  String get sendRequestScanWrongNetwork =>
      'This address belongs to a different network.';

  @override
  String get sendReviewAction => 'Review';

  @override
  String get sendReviewCalculatingFee => 'Calculating fee...';

  @override
  String get sendReviewConfirmAndSend => 'Confirm & send';

  @override
  String get sendReviewConfirmAndSendMobile => 'Confirm & Send';

  @override
  String get sendReviewConfirmDonation => 'Confirm donation';

  @override
  String get sendReviewConfirmWithLedger => 'Confirm with Ledger';

  @override
  String get sendReviewFeeUnavailable => 'Fee unavailable';

  @override
  String get sendReviewFinishingSyncButton => 'Finishing wallet sync...';

  @override
  String get sendReviewMovedToNewKeys => 'Moved to new keys';

  @override
  String sendReviewRequestedAmount(String amount) {
    return 'Requested $amount';
  }

  @override
  String get sendReviewRequestedBy => 'Requested by';

  @override
  String get sendReviewSigningTime => 'Signing time';

  @override
  String sendReviewSigningTimeMinutes(int minutes) {
    String _temp0 = intl.Intl.pluralLogic(
      minutes,
      locale: localeName,
      other: 'About $minutes min',
      one: 'About 1 min',
    );
    return '$_temp0';
  }

  @override
  String sendReviewSigningTimeSeconds(String seconds) {
    return 'About $seconds s';
  }

  @override
  String get sendReviewTitle => 'Review send';

  @override
  String get sendSaplingDownloadBody =>
      'To create this private transaction, your wallet needs to download about 50MB of cryptographic parameters.';

  @override
  String get sendSaplingDownloadNote =>
      'This happens once, then it\'s done.\nNetwork data charges may apply.';

  @override
  String get sendSaplingDownloadTitle => 'Download Required';

  @override
  String get sendScanDowngradePastedMalformedRequest =>
      'Pasted the address only — the payment request couldn\'t be read';

  @override
  String get sendScanDowngradePastedUnsupportedMemo =>
      'Pasted the address only — the request\'s message couldn\'t be read';

  @override
  String get sendScanDowngradeScannedMalformedRequest =>
      'Scanned the address only — the payment request couldn\'t be read';

  @override
  String get sendScanDowngradeScannedUnsupportedMemo =>
      'Scanned the address only — the request\'s message couldn\'t be read';

  @override
  String get sendScanMultipleRecipientsUnsupported =>
      'Vizor doesn’t support payment requests with multiple recipients.';

  @override
  String get sendScanNotZcashAddress => 'This QR code isn\'t a Zcash address.';

  @override
  String get sendScanQrSubtitle => 'Scan an address or payment request';

  @override
  String get sendScanQrTitle => 'Scan a QR Code';

  @override
  String get sendSendingToLabel => 'Sending to';

  @override
  String get sendSignConfirmTransaction => 'Confirm transaction';

  @override
  String sendSignConfirmTransactionOfTwo(int index) {
    return 'Confirm transaction $index of 2';
  }

  @override
  String get sendSpendableInfoLabel => 'Spendable balance info';

  @override
  String get sendSpendableTooltipBody =>
      'Change from your own payments requires 2 confirmations. Received funds require 2–6 confirmations depending on the amount. Shielded funds also need to be fully scanned.';

  @override
  String get sendSpendableTooltipTitle =>
      'Your spendable balance may be lower than your total balance.';

  @override
  String get sendSpendableVaultTooltipBody =>
      'Post-quantum funds require 2–6 confirmations before you can spend them, depending on the amount. This includes change from your own payments.';

  @override
  String get sendStatusDonationFailed => 'Donation failed';

  @override
  String get sendStatusDonationInProgress => 'Donation in progress...';

  @override
  String sendStatusFailureSummary(String amount, String recipient) {
    return '$amount to $recipient';
  }

  @override
  String get sendStatusLedgerAlmostDone => 'Almost done';

  @override
  String get sendStatusLedgerKeepConnected => 'Keep your Ledger connected';

  @override
  String get sendStatusLedgerReviewAndHold =>
      'Review the payment on your Ledger, then hold to sign';

  @override
  String get sendStatusLedgerSigning => 'Signing';

  @override
  String get sendStatusLedgerSigningDetail =>
      'Generating post-quantum signatures';

  @override
  String sendStatusLedgerTimeLeft(String seconds) {
    return 'About $seconds seconds left';
  }

  @override
  String get sendStatusLedgerTitle => 'Send in progress';

  @override
  String get sendStatusMobileConfirmSoon =>
      'It will confirm on-chain shortly. Track it in Activity.';

  @override
  String get sendStatusMobileDonationQueued => 'Donation queued';

  @override
  String get sendStatusMobileDonationSupport =>
      'Your support keeps Vizor going.';

  @override
  String get sendStatusMobileDonationThanks =>
      'Thank you for\nsupporting Vizor';

  @override
  String get sendStatusMobileNothingSent =>
      'Nothing was sent, your funds haven\'t moved. Try again.';

  @override
  String get sendStatusMobilePendingDefault =>
      'Your transaction was created and will be submitted automatically. Check the Activity page before sending again.';

  @override
  String get sendStatusMobileQueued => 'Queued to send';

  @override
  String get sendStatusMobileReturnToSettings => 'Return to settings';

  @override
  String sendStatusMobileSendAgainIn(String min, String max) {
    return 'It will confirm on-chain shortly. You can send again in $min–$max min.';
  }

  @override
  String get sendStatusMobileSendingDonation => 'Sending donation...';

  @override
  String get sendStatusMobileSent => 'Sent!';

  @override
  String get sendStatusMobileSubmitting =>
      'Submitting your transaction to the network...';

  @override
  String get sendStatusRetryAfterSync =>
      'Wait for wallet sync, then retry this signed transaction.';

  @override
  String get sendStatusRowStatus => 'Status';

  @override
  String get sendStatusScanKeystoneTitle => 'Scan your Keystone QR Code';

  @override
  String get sendStatusTitleInProgress => 'Send in progress...';

  @override
  String get sendStepEnterAmount => 'Enter Amount';

  @override
  String get sendStepReviewDonation => 'Review donation';

  @override
  String get sendStepReviewSend => 'Review Send';

  @override
  String sendTitle(String currency) {
    return 'Send $currency';
  }

  @override
  String get sendTransparentInputsHint =>
      'Sending to an exchange? Enable this if its deposit instructions require funds from a transparent address.';

  @override
  String get sendTransparentInputsRequired => 'Unshield and send';

  @override
  String get sendTransparentInputsWithdraw => 'Withdraw and send';

  @override
  String get sendTrySmallerAmount => 'Try a smaller amount';

  @override
  String get sendTxLimitExceededConsolidatable =>
      'This payment requires spending more notes at once than one transaction allows. Consolidate notes first, then try again.';

  @override
  String get sendTxLimitExceededTooLarge =>
      'This payment is too large to send in one transaction. Try sending a smaller amount in separate payments.';

  @override
  String sendUpToNow(String amount) {
    return 'You can send up to $amount now.';
  }

  @override
  String get sendUpgradeOldFunds => 'Upgrade old funds';

  @override
  String get sendUseMax => 'Use Max';

  @override
  String sendUseMaxSemantics(String spendable) {
    return 'Use maximum spendable balance, $spendable available';
  }

  @override
  String get sendUseMaxSemanticsShort => 'Use maximum spendable balance';

  @override
  String get sendVaultUnsupported =>
      'This address can’t receive funds from the vault.';

  @override
  String sendVerifyAddressPreviousTransactions(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count previous transactions',
      one: '1 previous transaction',
    );
    return '$_temp0';
  }

  @override
  String sendWaitingMoreInMinutes(String amount, String min, String max) {
    return '+$amount in $min–$max min';
  }

  @override
  String sendWaitingMoreInUnderMinute(String amount) {
    return '+$amount in under 1 min';
  }

  @override
  String sendWaitingReserved(String amount) {
    return '$amount reserved';
  }

  @override
  String get settingsAccountChangedPasscode =>
      'Selected account changed. Enter your passcode again.';

  @override
  String get settingsAccountChangedPassword =>
      'Selected account changed. Enter your password again.';

  @override
  String get settingsAccountUnavailable =>
      'The selected account is no longer available.';

  @override
  String get settingsBackToAccounts => 'Back to accounts';

  @override
  String settingsBiometricOffToast(String feature) {
    return '$feature off';
  }

  @override
  String settingsBiometricOnToast(String feature) {
    return '$feature on';
  }

  @override
  String settingsBiometricSetupFirst(String biometric) {
    return 'Set up $biometric in your device settings first.';
  }

  @override
  String settingsBiometricTurnOffBody(String feature) {
    return 'You will use your passcode to unlock Vizor. You can turn $feature back on in settings anytime.';
  }

  @override
  String settingsBiometricTurnOffTitle(String feature) {
    return 'Turn off $feature?';
  }

  @override
  String settingsBiometricUpdateFailed(String feature) {
    return 'Couldn\'t update $feature.';
  }

  @override
  String get settingsBip39PassphraseCopied => 'BIP39 passphrase copied';

  @override
  String get settingsBip39PassphraseCopy => 'Copy BIP39 passphrase';

  @override
  String get settingsBirthdayBlockHeight => 'Birthday block height';

  @override
  String get settingsBirthdayDate => 'Birthday date';

  @override
  String get settingsBirthdayDateCopied => 'Birthday date copied';

  @override
  String get settingsBirthdayHeightCopied => 'Birthday height copied';

  @override
  String get settingsConfirmAccessSubtitle => 'Confirm your access';

  @override
  String get settingsConfirmAccessTitle => 'Confirm access';

  @override
  String settingsCopyLabel(String label) {
    return 'Copy $label';
  }

  @override
  String settingsCopyLabelCopied(String label) {
    return '$label copied';
  }

  @override
  String settingsEndpointBalanceNote(String ticker) {
    return 'The wallet will show the balance from the last time it was successfully connected. It won\'t show any $ticker you recently received.';
  }

  @override
  String get settingsEndpointCloseSettings => 'Close endpoint settings';

  @override
  String get settingsEndpointConnectFailed =>
      'Couldn\'t connect to that endpoint. Check the host and port.';

  @override
  String get settingsEndpointCurrentPrefix => 'Current: ';

  @override
  String get settingsEndpointCustomise => 'Customise endpoint';

  @override
  String get settingsEndpointCustomize => 'Customize endpoint';

  @override
  String get settingsEndpointDefaultMarker => '(Default)';

  @override
  String get settingsEndpointSelectFromList => 'Select from the list';

  @override
  String get settingsEndpointTitle => 'Endpoint';

  @override
  String get settingsEndpointUpdating => 'Updating endpoint...';

  @override
  String get settingsEndpointWarningBlockchain =>
      'If the endpoint is configured wrong, your wallet won\'t be able to sync with the Zcash blockchain.';

  @override
  String get settingsEndpointWarningNetwork =>
      'If the endpoint is configured wrong, your wallet won\'t be able to sync with the Zcash network.';

  @override
  String get settingsEndpointsTitle => 'Endpoints';

  @override
  String get settingsEnterCurrentPasswordAgain =>
      'Enter your current password again.';

  @override
  String get settingsEnterCurrentPasswordFirst =>
      'Enter your current password first.';

  @override
  String get settingsEnterPasscodeTitle => 'Enter Passcode';

  @override
  String settingsExplorerCurrent(String explorer) {
    return 'Current: $explorer';
  }

  @override
  String settingsExplorerCurrentDefault(String host) {
    return 'Current: $host (default)';
  }

  @override
  String get settingsExplorerCustom => 'Custom';

  @override
  String get settingsExplorerCustomSubtitle => 'Any explorer you prefer';

  @override
  String get settingsExplorerErrorEmpty => 'Enter an explorer URL.';

  @override
  String get settingsExplorerErrorHost =>
      'Enter a host, like explorer.example.';

  @override
  String get settingsExplorerErrorScheme => 'Enter an http or https URL.';

  @override
  String get settingsExplorerPrivacyCopy =>
      'Transaction links open in this explorer. Use ZecBlock or another site you prefer. Opening a public explorer after you send can link your IP address to that transaction.';

  @override
  String get settingsExplorerPrivateCopy =>
      'ZecBlock isn\'t told which transaction you open, though it still sees your IP address. Pages take longer to load, and a new transaction shows up only after it\'s in a block.';

  @override
  String get settingsExplorerPrivateSubtitle => 'Explore privately';

  @override
  String get settingsExplorerSaveFailed => 'Couldn\'t save that explorer URL.';

  @override
  String settingsExplorerTemplateHint(String txid, String txHash) {
    return 'Put $txid or $txHash where the transaction ID goes, or enter just the domain.';
  }

  @override
  String get settingsExplorerTitle => 'Explorer';

  @override
  String get settingsExplorerUpdate => 'Update explorer';

  @override
  String get settingsExplorerUrlLabel => 'Explorer URL';

  @override
  String get settingsFlipToHide => 'Flip phone to hide';

  @override
  String get settingsFlipToHideDescription =>
      'Turn your phone face-down to hide amounts. To show them again, flip it face-down and back up within 2 seconds.';

  @override
  String get settingsFlipToHideUpdateFailed =>
      'Couldn\'t update flip to hide setting.';

  @override
  String get settingsHideBalanceOnUnlock => 'Hide balance on unlock';

  @override
  String get settingsHideBalanceOnUnlockDescription =>
      'Hide your balance every time you unlock. Tap the eye icon to show it again.';

  @override
  String get settingsHideBalanceOnUnlockUpdateFailed =>
      'Couldn\'t update hide balance on unlock setting.';

  @override
  String get settingsHideBalanceTitle => 'Hide balance';

  @override
  String get settingsIncorrectPasscode => 'Incorrect passcode';

  @override
  String get settingsKeepAwakeDescription =>
      'Prevents your phone from sleeping so sync can finish faster. The app still locks after 1 minute of inactivity.';

  @override
  String get settingsKeepAwakeUpdateFailed =>
      'Couldn\'t update screen awake setting.';

  @override
  String get settingsLanguageLabel => 'Language';

  @override
  String get settingsLanguageUpdateFailed => 'Couldn\'t update language.';

  @override
  String get settingsNearSwapPrivacyCheckingPastSwaps => 'Checking past swaps';

  @override
  String get settingsNearSwapPrivacyEnded =>
      'Not available since the NU9 upgrade. Swaps use regular Zcash addresses.';

  @override
  String get settingsNearSwapPrivacyHardware =>
      'Not available for this account. Its swaps use regular Zcash addresses.';

  @override
  String get settingsNearSwapPrivacyInfoChangesBody =>
      'Swaps that send ZEC are paid from your Ironwood balance only. A swap can take a few minutes to prepare while Vizor checks its address\'s history.';

  @override
  String get settingsNearSwapPrivacyInfoChangesTitle => 'What changes';

  @override
  String get settingsNearSwapPrivacyInfoEnded =>
      'Since the NU9 upgrade, new swaps use regular Zcash addresses. Payouts and refunds to one-time addresses you already used still belong to this wallet. If one is missing after a restore, run Check swap history.';

  @override
  String get settingsNearSwapPrivacyInfoLead =>
      'Each swap gives NEAR Intents a one-time Zcash address for its ZEC side, the payout when you receive ZEC or the refund when you send it. Even a future quantum computer can\'t tie it to this wallet.';

  @override
  String get settingsNearSwapPrivacyInfoLimitsBody =>
      'It keeps these addresses from being tied to your wallet; it doesn\'t change how your funds are secured. Addresses you enter yourself, like an Ethereum address you reuse, can still link your swaps. Keystone and Ledger accounts use regular addresses.';

  @override
  String get settingsNearSwapPrivacyInfoLimitsTitle => 'What it doesn\'t cover';

  @override
  String get settingsNearSwapPrivacyInfoRestore =>
      'After a restore, your wallet finds these payments privately on its own. If this is off when you restore, payouts of swaps into ZEC show up once you turn it on or run Check swap history. Turning this off only gives new swaps regular addresses. Payouts and refunds to one-time addresses you already used still show up.';

  @override
  String get settingsNearSwapPrivacyInfoRestoreTitle =>
      'After a restore, or while it is off';

  @override
  String get settingsNearSwapPrivacyInfoReuse =>
      'A payout address from a quote that expired unpaid can be used again for a later quote. Rarely, two devices with the same wallet that quote at the same moment get the same address. NEAR can see that those quotes share an address, but still not which wallet it belongs to.';

  @override
  String get settingsNearSwapPrivacyInfoReuseTitle =>
      'When a payout address is shared';

  @override
  String get settingsNearSwapPrivacyLabel => 'Enhance swap privacy';

  @override
  String get settingsNearSwapPrivacyLearnMore => 'Learn more';

  @override
  String get settingsNearSwapPrivacyLearnMoreSemantics =>
      'Learn more about Enhance swap privacy';

  @override
  String get settingsNearSwapPrivacyOff => 'Swaps use regular Zcash addresses.';

  @override
  String get settingsNearSwapPrivacyOn => 'Swaps use one-time Zcash addresses.';

  @override
  String get settingsNearSwapPrivacyUnavailable => 'Not available';

  @override
  String get settingsNearSwapPrivacyUnknown =>
      'Vizor couldn\'t read your saved choice. Set it again to swap.';

  @override
  String get settingsNearSwapPrivacyVault =>
      'Swaps use one-time Zcash addresses. To spend payouts and refunds, turn on One-time address signing in Vizor Vault under Settings > Experimental.';

  @override
  String get settingsNewBadge => 'New';

  @override
  String get settingsNoActiveAccount => 'No active account is selected.';

  @override
  String get settingsPasscodeCheckFailed =>
      'Couldn\'t check your passcode. Please try again.';

  @override
  String get settingsPasscodeMustDiffer =>
      'Your new passcode must be different.';

  @override
  String get settingsPasscodeRotationRecoveryFailed =>
      'We couldn\'t verify the previous passcode change. Keep your secret passphrase available before trying again.';

  @override
  String get settingsPasscodeUpdateFailed =>
      'Couldn\'t update your passcode. Please try again.';

  @override
  String get settingsPasscodeUpdatedToast => 'Passcode updated';

  @override
  String get settingsPasscodeVerifyFailed =>
      'Couldn\'t verify the passcode. Try again.';

  @override
  String get settingsPasswordHint => 'Your password...';

  @override
  String get settingsPasswordMinimumHint =>
      'Minimum 8 characters. Add numbers and symbols, or make it longer, for stronger security.';

  @override
  String get settingsPasswordRotationRecoveryFailed =>
      'We couldn\'t verify the previous password change. Please keep your secret passphrase available before trying again.';

  @override
  String get settingsPasswordUpdateFailed =>
      'Couldn\'t update your password. Please try again.';

  @override
  String get settingsPfpSamurai => 'Samurai';

  @override
  String get settingsPfpViking => 'Viking';

  @override
  String get settingsPirActive => 'Current server';

  @override
  String get settingsPirAutoDetail => 'Choose the fastest compatible server';

  @override
  String get settingsPirCheckingUpdates => 'Checking for updates…';

  @override
  String get settingsPirChooseServer => 'Choose a server';

  @override
  String get settingsPirConfigOpenFailed =>
      'Couldn\'t open the config repository.';

  @override
  String get settingsPirCustomInvalid =>
      'The saved custom server is invalid. Edit it or choose another server.';

  @override
  String get settingsPirCustomOnly =>
      'Private queries use only this server. If it’s unavailable, Ironwood recovery asks before switching to public queries.';

  @override
  String get settingsPirCustomServer => 'Custom server';

  @override
  String get settingsPirCustomServerEllipsis => 'Custom server…';

  @override
  String get settingsPirCustomUrlInvalid =>
      'Enter an HTTPS base URL without credentials, a query or a fragment.';

  @override
  String get settingsPirEditCustomServer => 'Edit custom server…';

  @override
  String get settingsPirEndpoint => 'PIR endpoint';

  @override
  String get settingsPirFallback => 'Using a backup server';

  @override
  String get settingsPirIncompatible => 'Incompatible version';

  @override
  String get settingsPirListLoadFailed =>
      'Couldn\'t load the server list. Try again or enter a custom server.';

  @override
  String get settingsPirListUpdateFailed =>
      'Couldn\'t update the server list. Using the last list loaded.';

  @override
  String get settingsPirListUpdateFailedCustom =>
      'Couldn\'t update the list. Your custom server is still selected.';

  @override
  String get settingsPirLoadingServers => 'Loading the server list…';

  @override
  String get settingsPirNoCompatible =>
      'No compatible server is available. Retrying…';

  @override
  String get settingsPirNoServers =>
      'No servers are offered yet. You can enter a custom server.';

  @override
  String get settingsPirOpenOnGithub => 'Open on GitHub';

  @override
  String get settingsPirOperators => 'For server operators';

  @override
  String get settingsPirOutdated => 'Out of date';

  @override
  String get settingsPirRestored =>
      'Switched back to your private query server.';

  @override
  String get settingsPirServerChangeFailed =>
      'Couldn\'t change server. Try again.';

  @override
  String get settingsPirServerCloseLabel =>
      'Close private query server settings';

  @override
  String get settingsPirServerRemoved =>
      'The server you chose is no longer offered. Choose another to resume private queries.';

  @override
  String get settingsPirServerSettingsLabel => 'Private query server settings';

  @override
  String get settingsPirServerTitle => 'Private query server';

  @override
  String get settingsPirServers => 'PIR servers';

  @override
  String get settingsPirSettingsReadFailed =>
      'Couldn\'t read the private query server settings.';

  @override
  String get settingsPirShareServer => 'Share your server';

  @override
  String get settingsPirSuggestServer => 'Suggest a PIR server';

  @override
  String get settingsPirSwitched =>
      'Switched to a backup private query server.';

  @override
  String get settingsPirUnavailable =>
      'Private queries are unavailable on this network.';

  @override
  String get settingsPirUpdatingServer => 'Updating server…';

  @override
  String get settingsPirUseCustomServer => 'Use custom server';

  @override
  String get settingsPqDiscoveryBehind =>
      'The PIR server is behind, so recent PQ payments may be missing. Vizor checks again on the next sync.';

  @override
  String get settingsPqDiscoveryBoth => 'Run both';

  @override
  String get settingsPqDiscoveryBothCopy =>
      'Runs full scan and PIR together. Helpful for legacy wallets who used both modes.';

  @override
  String get settingsPqDiscoveryCopy =>
      'Choose how this wallet finds incoming PQ payments.';

  @override
  String get settingsPqDiscoveryDiffers =>
      'The last PIR check didn\'t match scanning. Your balance comes from scanning.';

  @override
  String get settingsPqDiscoveryIncomplete =>
      'The last PIR lookup failed, so recent PQ payments may be missing. Vizor tries again on the next sync.';

  @override
  String get settingsPqDiscoveryNotCompared =>
      'The last PIR check failed. Scanning still finds all payments.';

  @override
  String get settingsPqDiscoveryPir => 'PIR';

  @override
  String get settingsPqDiscoveryPirCopy =>
      'Uses less data. Skips incoming memos and may miss payments to older addresses.';

  @override
  String get settingsPqDiscoveryPrivateLookup => 'Private lookup (PIR)';

  @override
  String get settingsPqDiscoveryRecommended => 'Recommended';

  @override
  String get settingsPqDiscoveryRestore =>
      'After restoring, use Full scan to sync 122 new blocks (about an hour) before sending with PIR.';

  @override
  String get settingsPqDiscoveryScanning => 'Full scan';

  @override
  String get settingsPqDiscoveryScanningCopy =>
      'Downloads and checks every PQ payment.';

  @override
  String get settingsPqDiscoveryShare =>
      'Share your new PQ address from Receive.';

  @override
  String get settingsPqDiscoveryTitle => 'PQ payment discovery';

  @override
  String get settingsPqDiscoveryUpdateFailed =>
      'Couldn\'t update PQ payment discovery.';

  @override
  String get settingsPqDiscoveryWarning =>
      'Try to use one mode for the life of this wallet. If you switch, use Full scan or Run both to check older addresses.';

  @override
  String get settingsPrivacyTitle => 'Privacy';

  @override
  String get settingsPrivateQueriesCopy =>
      'Experimental. Recovers transparent funds privately, preventing the server from learning your transparent addresses. Looks up supported transactions without revealing their IDs to servers.';

  @override
  String get settingsPrivateQueriesIosNote =>
      'While on, migration confirmations are checked only when Vizor is open.';

  @override
  String get settingsPrivateQueriesLabel => 'Private queries';

  @override
  String get settingsPrivateQueriesTurnOffBody =>
      'Vizor will rebuild your transparent history publicly, allowing the server to learn all your addresses.';

  @override
  String get settingsPrivateQueriesTurnOffDisclosure =>
      'The server receives every transparent address of every account and the IDs of transactions private recovery found. It can link them to each other and, without Tor, to your IP address.';

  @override
  String get settingsPrivateQueriesTurnOffTitle => 'Turn off private queries?';

  @override
  String get settingsProfilePictureCustom => 'Custom';

  @override
  String get settingsRowAboutVizor => 'About Vizor';

  @override
  String get settingsRowAccountNameMobile => 'Account Name';

  @override
  String get settingsRowAddressBook => 'Address book';

  @override
  String get settingsRowChangePasscode => 'Change passcode';

  @override
  String get settingsRowChangePassword => 'Change password';

  @override
  String get settingsRowLinkMobile => 'Link Vizor mobile';

  @override
  String get settingsRowMyGiftCards => 'My gift cards';

  @override
  String get settingsRowProfilePicture => 'Profile picture';

  @override
  String get settingsRowProfilePictureMobile => 'Profile Picture';

  @override
  String get settingsRowSecretPassphrase => 'Secret passphrase';

  @override
  String get settingsRowUpdates => 'Updates';

  @override
  String get settingsRowViewingKeyMobile => 'Viewing Key';

  @override
  String get settingsSectionAccount => 'Account';

  @override
  String get settingsSectionAdvanced => 'Advanced';

  @override
  String get settingsSectionDangerZone => 'Danger zone';

  @override
  String get settingsSectionMisc => 'Misc';

  @override
  String get settingsSectionPersonal => 'Personal';

  @override
  String get settingsSectionSystem => 'System';

  @override
  String get settingsSeedBackupSaveFailed => 'Couldn’t save that. Try again.';

  @override
  String get settingsSeedBiometricReason =>
      'Confirm access to your secret passphrase';

  @override
  String get settingsSeedCopiedToast => 'Secret passphrase copied';

  @override
  String get settingsSeedHeadingSubtitle =>
      'This is the master key to your wallet.\nDon’t share it with anyone.';

  @override
  String get settingsSeedLoadFailed =>
      'Couldn\'t load your secret passphrase. Please try again.';

  @override
  String get settingsSeedPasswordSubtitle => 'To view the secret passphrase.';

  @override
  String get settingsSeedRemindLater => 'Remind me later';

  @override
  String get settingsSeedScreenshotAck => 'I understand';

  @override
  String settingsSeedScreenshotBody(String highlight) {
    return '$highlight. Anyone who has access to your phone or your photo library will be able to see your Secret Passphrase. Write down your Phrase on a piece of paper instead.';
  }

  @override
  String get settingsSeedScreenshotBodyLead => 'Screenshots are not reliable';

  @override
  String get settingsSeedScreenshotTitle =>
      'Don’t take screenshots of your Secret Passphrase';

  @override
  String get settingsSeedUnavailableAccount =>
      'Secret passphrase is not available for this account.';

  @override
  String get settingsSeedUnavailableHardware =>
      'Secret passphrase is not available for hardware accounts.';

  @override
  String get settingsSeedWrittenDown => 'I’ve written it down';

  @override
  String get settingsSetNewPasscodeTitle => 'Set New Passcode';

  @override
  String get settingsStatusOff => 'Off';

  @override
  String get settingsStatusOn => 'On';

  @override
  String get settingsSwapHistoryCheckAgainButton => 'Check again';

  @override
  String get settingsSwapHistoryCheckButton => 'Check swap history';

  @override
  String get settingsSwapHistoryChecking =>
      'Checking… this can take a few minutes.';

  @override
  String get settingsSwapHistoryContinuing =>
      'The check will keep going while Vizor is open.';

  @override
  String get settingsSwapHistoryDone => 'Check complete.';

  @override
  String get settingsSwapHistoryFailed =>
      'Swap history can\'t be checked right now. Try again later.';

  @override
  String get settingsSwapHistoryIdle => 'Missing a payout or refund?';

  @override
  String get settingsSwapHistoryNotStarted =>
      'The check couldn\'t start. Try again in a moment.';

  @override
  String get settingsSwapHistoryPauseButton => 'Pause';

  @override
  String get settingsSwapHistoryPauseFailed =>
      'Couldn\'t pause the check. Try again.';

  @override
  String get settingsSwapHistoryPaused => 'Paused. Check again to resume.';

  @override
  String get settingsSwapHistoryWaitingForService =>
      'The swap recovery service hasn\'t caught up with this wallet yet. Try again in a few minutes.';

  @override
  String get settingsSwapHistoryWaitingForSync =>
      'Waiting for wallet sync. Try again in a few minutes.';

  @override
  String get settingsSwapHistoryWalletChanged =>
      'The check stopped because the wallet changed. Try again.';

  @override
  String get settingsThemeDark => 'Dark';

  @override
  String get settingsThemeLight => 'Light';

  @override
  String get settingsThemeSystem => 'System';

  @override
  String get settingsThemeSystemAuto => 'System (Auto)';

  @override
  String get settingsThemeTitle => 'Theme';

  @override
  String get settingsThemeUpdateFailed => 'Couldn\'t update theme.';

  @override
  String get settingsTorDescBootstrapFailed =>
      'Vizor could not connect to Tor. Requests stay blocked until it connects or you turn Tor off.';

  @override
  String get settingsTorDescConnected =>
      'Vizor uses Tor to protect your IP address. Links opened in other apps use those apps’ network settings.';

  @override
  String get settingsTorDescConnectedIos =>
      'Vizor uses Tor to protect your IP address. Ironwood private migration uses a direct connection while Vizor is closed. Links opened in other apps use those apps’ network settings.';

  @override
  String get settingsTorDescConnectedNoUpdates =>
      'Vizor uses Tor to protect your IP address, but software updates are unavailable.';

  @override
  String get settingsTorDescConnecting =>
      'New requests wait until the Tor connection is ready. Turn Tor off to stop connecting and use a direct connection.';

  @override
  String get settingsTorDescConnectingLinux =>
      'New requests wait until the Tor connection is ready. Turn Tor off to stop connecting and use a direct connection. Update pages and downloads opened in another app use that app’s connection.';

  @override
  String get settingsTorDescConnectionFailed =>
      'Direct requests remain blocked. Try again or turn off Tor.';

  @override
  String get settingsTorDescDirectNoUpdates =>
      'Network requests connect directly. Software updates are unavailable.';

  @override
  String get settingsTorDescDisableNotSaved =>
      'Requests now use a direct connection, but Vizor could not save the change. Tor turns back on the next time you open the app.';

  @override
  String get settingsTorDescEnableNotSaved =>
      'Vizor could not save the change, so Tor was not turned on. Requests keep using a direct connection.';

  @override
  String get settingsTorDescOff =>
      'Tor is off. Requests to the Zcash network, in-app services, and software updates connect directly.';

  @override
  String get settingsTorDescOffLinux =>
      'Tor is off. Vizor requests, including software update checks, connect directly. Update pages and downloads open in another app.';

  @override
  String get settingsTorDescOffMobile =>
      'Wallet sync and in-app requests connect directly. Turn Tor on to protect your IP address.';

  @override
  String get settingsTorDescSwitchFailed =>
      'Vizor could not switch to a direct connection. Try again.';

  @override
  String get settingsTorDescSwitchFailedStillOn =>
      'Vizor could not switch to a direct connection. Tor is still on and requests keep going through it.';

  @override
  String get settingsTorDescSwitching =>
      'Vizor is switching network requests and software updates to a direct connection.';

  @override
  String get settingsTorDescSwitchingLinux =>
      'Vizor is switching its requests, including software update checks, to a direct connection.';

  @override
  String get settingsTorDescSwitchingMobile =>
      'Vizor is switching network requests to a direct connection.';

  @override
  String get settingsTorGeneralDescription =>
      'Use Tor to protect your IP address. Other apps use their own network settings.';

  @override
  String get settingsTorGeneralIosSuffix =>
      ' Ironwood private migration connects directly while Vizor is closed.';

  @override
  String get settingsTorRetryUpdates => 'Retry updates';

  @override
  String get settingsTorStatusConnected => 'Connected';

  @override
  String get settingsTorStatusConnectionFailed => 'Connection failed';

  @override
  String get settingsTorStatusDirect => 'Direct';

  @override
  String get settingsTorStatusNotSaved => 'Setting not saved';

  @override
  String get settingsTorStatusSwitchFailed => 'Switch failed';

  @override
  String get settingsTorStatusSwitching => 'Switching…';

  @override
  String get settingsTorStatusSwitchingDirect => 'Switching to direct…';

  @override
  String get settingsTorStopConnecting => 'Stop connecting to Tor';

  @override
  String get settingsTorTryDirect => 'Try direct connection';

  @override
  String get settingsTorUse => 'Use Tor';

  @override
  String get settingsTurnOffConfirm => 'Turn off';

  @override
  String settingsUninstallActiveSwaps(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count active swaps',
      one: '1 active swap',
    );
    return 'This wallet has $_temp0. Wait for them to complete before uninstalling.';
  }

  @override
  String get settingsUninstallClaimCheckFailed =>
      'Couldn\'t check for incoming gift cards. Try again before uninstalling.';

  @override
  String get settingsUninstallCloseApp => 'Close Vizor';

  @override
  String get settingsUninstallDeviceGeneric => 'this device';

  @override
  String get settingsUninstallDeviceMac => 'this Mac';

  @override
  String get settingsUninstallDevicePc => 'this PC';

  @override
  String get settingsUninstallDoneTitle => 'Your data has been removed';

  @override
  String get settingsUninstallFinishGeneric =>
      'To finish uninstallation, remove the Vizor app from this device.';

  @override
  String get settingsUninstallFinishMac =>
      'To finish uninstallation, remove the Vizor app from Applications.';

  @override
  String get settingsUninstallFinishWindows =>
      'To finish uninstallation, uninstall Vizor from Windows settings.';

  @override
  String get settingsUninstallPasswordSubtitle => 'To uninstall Vizor.';

  @override
  String get settingsUninstallRemovingTitle => 'Removing data...';

  @override
  String get settingsUninstallSwapCheckFailed =>
      'Couldn\'t check for active swaps. Try again before uninstalling.';

  @override
  String get settingsUninstallTitle => 'Uninstall Vizor';

  @override
  String get settingsUninstallWipeFailed =>
      'Couldn\'t finish removing data. Please try again.';

  @override
  String settingsUninstallWipeSubtitle(String device) {
    return 'Vizor will delete wallet data and secure storage from $device. Unshared gift card links will be permanently lost.';
  }

  @override
  String get settingsUpdateApplying => 'Applying';

  @override
  String get settingsUpdateAvailable => 'Available';

  @override
  String get settingsUpdateCheck => 'Check';

  @override
  String get settingsUpdateCheckForUpdates => 'Check for updates';

  @override
  String get settingsUpdateChecking => 'Checking';

  @override
  String get settingsUpdateCurrentLabel => 'Current';

  @override
  String get settingsUpdateDownloadButton => 'Download update';

  @override
  String get settingsUpdateDownloadingButton => 'Downloading…';

  @override
  String get settingsUpdatePasswordTitle => 'Update password';

  @override
  String get settingsUpdateRestartButton => 'Restart to update';

  @override
  String get settingsUpdateRestartingButton => 'Restarting…';

  @override
  String settingsUpdateStatusAvailable(String version) {
    return 'Version $version is available.';
  }

  @override
  String get settingsUpdateStatusChecking => 'Checking for updates.';

  @override
  String settingsUpdateStatusDownloading(String percent) {
    return 'Downloading $percent%.';
  }

  @override
  String get settingsUpdateStatusIdle => 'Ready to check for updates.';

  @override
  String settingsUpdateStatusReady(String version) {
    return 'Version $version is ready.';
  }

  @override
  String get settingsUpdateStatusRestarting => 'Restarting Vizor.';

  @override
  String get settingsUpdateStatusUnsupported =>
      'Updates are available in the installed Windows app.';

  @override
  String get settingsUpdateStatusUpToDate => 'Vizor is up to date.';

  @override
  String get settingsUpdateUnavailable => 'Unavailable';

  @override
  String get settingsUpdateUpToDate => 'Up to date';

  @override
  String get settingsUpdatingPassword => 'Updating password...';

  @override
  String settingsVersionFooterLabel(String version) {
    return 'Vizor, version $version';
  }

  @override
  String get settingsViewingKeyBiometricReason =>
      'Confirm access to your viewing key';

  @override
  String get settingsViewingKeyChoiceSharingWarning =>
      'Share only with trusted parties. Both keys may reveal transparent balances and spending.';

  @override
  String get settingsViewingKeyChooseTitle => 'Choose what others can view';

  @override
  String get settingsViewingKeyConfirmAgain =>
      'Confirm access again to try loading this key.';

  @override
  String get settingsViewingKeyCopied => 'Viewing key copied';

  @override
  String get settingsViewingKeyCopy => 'Copy viewing key';

  @override
  String get settingsViewingKeyCopyFailed =>
      'Couldn\'t copy the viewing key. Try again.';

  @override
  String get settingsViewingKeyExplanation =>
      'Reveals your balance and all past and future transactions. It cannot spend ZEC.';

  @override
  String get settingsViewingKeyFormatQr => 'QR code';

  @override
  String get settingsViewingKeyFormatText => 'Text';

  @override
  String get settingsViewingKeyFullDescription =>
      'Balance, incoming and outgoing transactions.';

  @override
  String get settingsViewingKeyIncomingExplanation =>
      'Reveals past and future incoming payments. It cannot spend ZEC.';

  @override
  String get settingsViewingKeyIncomingOnly => 'Incoming only';

  @override
  String get settingsViewingKeyIncomingOnlyDescription =>
      'Incoming transactions only.';

  @override
  String get settingsViewingKeyIncomingWarningTitle =>
      'This key reveals incoming payments';

  @override
  String get settingsViewingKeyLoadFailedTitle =>
      'Couldn\'t load the viewing key';

  @override
  String get settingsViewingKeyPasswordSubtitle => 'To view the viewing key.';

  @override
  String get settingsViewingKeyQrFull => 'Full viewing key QR code';

  @override
  String get settingsViewingKeyQrIncoming => 'Incoming viewing key QR code';

  @override
  String get settingsViewingKeyTitle => 'Viewing key';

  @override
  String get settingsViewingKeyTryCopyAgain => 'Try copying again';

  @override
  String get settingsViewingKeyTypeFull => 'Full viewing key';

  @override
  String get settingsViewingKeyTypeIncoming => 'Incoming key';

  @override
  String get settingsViewingKeyWarningTitle =>
      'This key reveals your transactions';

  @override
  String get settingsWalletSessionChanged =>
      'The wallet session changed. Enter your password again.';

  @override
  String get settingsWinUpdateContinueTor => 'Continue with Tor';

  @override
  String get settingsWinUpdateStartFailedTitle => 'Couldn\'t start the update';

  @override
  String get settingsWinUpdateTorBlockedBody =>
      'Vizor kept direct requests blocked. Retry updates in Settings, or turn off Tor and try the download again.';

  @override
  String get settingsWinUpdateTorBlockedTitle =>
      'Software updates unavailable over Tor';

  @override
  String get settingsWinUpdateTorChoiceBody =>
      'Updating over Tor may take longer. Turning Tor off switches all Vizor network requests to a direct connection.';

  @override
  String get settingsWinUpdateTorChoiceTitle => 'Use Tor for this update?';

  @override
  String get settingsWinUpdateTorOffFailedBody =>
      'Tor remains on, so Vizor kept the update blocked. Try again, or turn off Tor in Settings before downloading.';

  @override
  String get settingsWinUpdateTorOffFailedTitle => 'Couldn\'t turn off Tor';

  @override
  String get settingsWinUpdateTurnOffTorAndUpdate => 'Turn off Tor and update';

  @override
  String get settingsWinUpdateUnavailableBody =>
      'Tor is off, but software updates are still unavailable. Retry updates in Settings before downloading.';

  @override
  String get settingsWinUpdateUnavailableTitle =>
      'Software updates unavailable';

  @override
  String get sharedPaymentImageNoCode =>
      'The shared image doesn\'t contain a QR code.';

  @override
  String get sharedPaymentImageSeveralCodes =>
      'The shared image contains more than one QR code.';

  @override
  String get sharedPaymentImageUnreadable =>
      'Vizor couldn\'t read the shared image.';

  @override
  String get sharedPaymentNoPayment =>
      'Shared content doesn\'t include a Zcash address or payment link.';

  @override
  String get sidebarAccountNameFallback => 'Username';

  @override
  String get sidebarAddressCopyFailed => 'Address couldn\'t be copied';

  @override
  String get sidebarHideBalance => 'Hide balance';

  @override
  String get sidebarMigrationNeedsInput => 'Needs input';

  @override
  String get sidebarMyAccounts => 'My accounts';

  @override
  String get sidebarShieldedAddressCopied => 'Shielded address copied';

  @override
  String get sidebarShowBalance => 'Show balance';

  @override
  String get signerComingToVault => 'This feature is coming to Vizor Vault.';

  @override
  String get swapActionAddRecipientAddress => 'Add recipient address';

  @override
  String get swapActionAddRefundAddress => 'Add refund address';

  @override
  String get swapActionGetConfidentialQuote => 'Get confidential quote';

  @override
  String get swapActionGettingQuote => 'Getting quote';

  @override
  String swapActivityAddressBookRefund(String symbol) {
    return '$symbol refund';
  }

  @override
  String swapActivityDeadlineHours(int hours) {
    return '${hours}hrs';
  }

  @override
  String swapActivityDeadlineMinutes(int minutes) {
    return '${minutes}mins';
  }

  @override
  String get swapActivityDepositAmount => 'Deposit amount';

  @override
  String get swapActivityDepositAssetFallback => 'deposit asset';

  @override
  String swapActivityDepositInstructionDepositLabel(String symbol) {
    return '$symbol deposit';
  }

  @override
  String get swapActivityDepositInstructionReuseWarning =>
      'Do not reuse this address';

  @override
  String swapActivityDepositInstructionSendFromSource(String symbol) {
    return 'Send $symbol from source chain';
  }

  @override
  String swapActivityDepositInstructionSourceDepositLabel(String symbol) {
    return '$symbol source deposit';
  }

  @override
  String swapActivityDepositInstructionSubmit(String symbol) {
    return 'Submit $symbol deposit';
  }

  @override
  String swapActivityDepositInstructionTxHashHint(String symbol) {
    return '$symbol source-chain transaction hash';
  }

  @override
  String swapActivityDepositInstructionTxHashLabel(String symbol) {
    return '$symbol deposit tx hash';
  }

  @override
  String get swapActivityDetailConfiguredQuote => 'Configured quote';

  @override
  String swapActivityDetailDeliveryTx(String symbol) {
    return '$symbol delivery tx';
  }

  @override
  String get swapActivityDetailDepositDeadline => 'Deposit deadline';

  @override
  String swapActivityDetailDepositTo(String symbol) {
    return 'Deposit $symbol to';
  }

  @override
  String swapActivityDetailDepositTx(String symbol) {
    return '$symbol deposit tx';
  }

  @override
  String get swapActivityDetailDetectedDeposit => 'Detected deposit';

  @override
  String get swapActivityDetailFees => 'Fees';

  @override
  String get swapActivityDetailIncluded => 'Included';

  @override
  String get swapActivityDetailIncludedInRate => 'Included in shown rate';

  @override
  String get swapActivityDetailMissingDeposit => 'Missing deposit';

  @override
  String get swapActivityDetailRealizedSlippage => 'Realized slippage';

  @override
  String get swapActivityDetailRequiredDeposit => 'Required deposit';

  @override
  String swapActivityDetailSourceTxShielded(String symbol) {
    return '$symbol tx (shielded)';
  }

  @override
  String get swapActivityDetailTotalFees => 'Total fees';

  @override
  String get swapActivityExpectedToReceive => 'Expected to receive';

  @override
  String get swapActivityIncompleteDeposit => 'Incomplete deposit';

  @override
  String get swapActivityIncompletePayment => 'Incomplete payment';

  @override
  String get swapActivityLastCheckJustNow => 'Last check: just now';

  @override
  String swapActivityLastCheckMinutesAgo(int minutes) {
    return 'Last check: ${minutes}m ago';
  }

  @override
  String get swapActivityNotReported => 'Not reported';

  @override
  String get swapActivityPaidSuccessfullyTitle => 'Paid successfully';

  @override
  String get swapActivityPayInProgressTitle => 'Pay in progress...';

  @override
  String get swapActivityPaymentComplete => 'Payment complete';

  @override
  String swapActivityPickerNoRecipients(String symbol) {
    return 'No saved $symbol recipients';
  }

  @override
  String swapActivityPickerNoRefunds(String symbol) {
    return 'No saved $symbol refunds';
  }

  @override
  String swapActivityPickerRecipientsTitle(String symbol) {
    return '$symbol recipients';
  }

  @override
  String swapActivityPickerRefundsTitle(String symbol) {
    return '$symbol refunds';
  }

  @override
  String get swapActivityReceiveAssetFallback => 'receive asset';

  @override
  String get swapActivityRecipientReceived => 'Recipient received';

  @override
  String swapActivityStateAddressOrAccountHint(String chain) {
    return '$chain address or account';
  }

  @override
  String swapActivityStateAssetUnsupported(String symbol, String chain) {
    return '$symbol on $chain is not currently supported.';
  }

  @override
  String swapActivityStateDecimalPlaces(String symbol, int decimals) {
    return '$symbol supports up to $decimals decimal places.';
  }

  @override
  String get swapActivityStateDestination => 'Destination';

  @override
  String swapActivityStateQuoteHigher(String percent) {
    return 'Live quote is $percent% higher than the earlier estimate. Check the guaranteed minimum before you continue.';
  }

  @override
  String swapActivityStateQuoteLower(String percent) {
    return 'Live quote is $percent% lower than the earlier estimate. Check the guaranteed minimum before you continue.';
  }

  @override
  String swapActivityStateQuoteUsesDifferentSell(
    String liveAmount,
    String estimateAmount,
    String symbol,
  ) {
    return 'Live quote uses $liveAmount $symbol instead of $estimateAmount $symbol. Check the guaranteed minimum before you continue.';
  }

  @override
  String get swapActivityStatusAwaitingDeposit => 'Awaiting deposit';

  @override
  String get swapActivityStatusAwaitingExternalDeposit =>
      'Awaiting external deposit';

  @override
  String get swapActivityStatusComplete => 'Complete';

  @override
  String get swapActivityStatusDepositObserved => 'Deposit observed';

  @override
  String get swapActivityStatusExpired => 'Expired';

  @override
  String get swapActivityStatusProcessing => 'Processing';

  @override
  String get swapActivityStepConvert => 'Convert';

  @override
  String get swapActivityStepConvertDescription =>
      'Converting the shielded spend into the payment asset.';

  @override
  String get swapActivityStepConverting => 'Converting...';

  @override
  String swapActivityStepDeliver(String symbol) {
    return 'Deliver $symbol';
  }

  @override
  String swapActivityStepDeliverActive(String symbol) {
    return 'Deliver $symbol...';
  }

  @override
  String get swapActivityStepDeliverPayDescription =>
      'Delivering the payment to the recipient address.';

  @override
  String get swapActivityStepDeliverSwapDescription =>
      'Delivering the output asset to the recipient address.';

  @override
  String swapActivityStepDelivering(String symbol) {
    return 'Delivering $symbol...';
  }

  @override
  String swapActivityStepDeposit(String symbol) {
    return 'Deposit $symbol';
  }

  @override
  String get swapActivityStepDepositConfirmation => 'Deposit confirmation';

  @override
  String get swapActivityStepDepositConfirmationActive =>
      'Deposit confirmation...';

  @override
  String get swapActivityStepDepositConfirmationDescription =>
      'Confirming the deposit before the swap route starts.';

  @override
  String swapActivityStepDeposited(String symbol) {
    return '$symbol Deposited';
  }

  @override
  String swapActivityStepDepositing(String symbol) {
    return 'Depositing $symbol...';
  }

  @override
  String get swapActivityStepFindingPayoutDescription =>
      'NEAR sent it to your one-time address. Vizor is finding it.';

  @override
  String get swapActivityStepRecipientReceives => 'Recipient receives';

  @override
  String swapActivityStepRecipientReceivesAsset(String symbol) {
    return 'Recipient receives $symbol...';
  }

  @override
  String get swapActivityStepRecipientReceivesDescription =>
      'Confirming the recipient-side payment.';

  @override
  String swapActivityStepSend(String symbol) {
    return 'Send $symbol';
  }

  @override
  String swapActivityStepSendActive(String symbol) {
    return 'Send $symbol...';
  }

  @override
  String swapActivityStepSending(String symbol) {
    return 'Sending $symbol...';
  }

  @override
  String swapActivityStepSent(String symbol) {
    return '$symbol sent';
  }

  @override
  String get swapActivityStepSentAwaitingDetection =>
      'Waiting for NEAR Intents to detect your deposit.';

  @override
  String get swapActivityStepSourceDescription =>
      'Confirm waiting for the source chain and provider to recognise the deposit';

  @override
  String swapActivityStepSpend(String symbol) {
    return 'Spend $symbol';
  }

  @override
  String get swapActivityStepSpendDescription =>
      'Spending from shielded balance.';

  @override
  String swapActivityStepSpending(String symbol) {
    return 'Spending $symbol...';
  }

  @override
  String swapActivityStepSpent(String symbol) {
    return '$symbol spent';
  }

  @override
  String get swapActivityStepSwap => 'Swap';

  @override
  String get swapActivityStepSwapActive => 'Swap...';

  @override
  String get swapActivityStepSwapDescription =>
      'The provider is executing the swap route.';

  @override
  String get swapActivitySwapCompleted => 'Swap completed';

  @override
  String get swapActivitySwapInProgress => 'Swap in progress...';

  @override
  String get swapActivityTooltipFees =>
      'Covers our fee and the route providers\' costs to process this swap. Already included in the rate above.';

  @override
  String swapActivityTooltipMinimumReceive(String symbol) {
    return 'The lowest amount of $symbol you\'ll get after slippage. You may get more, never less.';
  }

  @override
  String get swapActivityTooltipMinimumReceiveGeneric =>
      'The lowest amount you\'ll get after slippage. You may get more, never less.';

  @override
  String get swapActivityTooltipPriceProtection =>
      'How much of the received amount your slippage tolerance protects. The swap is refunded if the rate moves past this.';

  @override
  String get swapActivityTooltipStatusDetail =>
      'Details are based on the latest swap record and provider status.';

  @override
  String swapActivityUnusedAsset(String symbol) {
    return 'Unused $symbol';
  }

  @override
  String get swapActivityYouPaid => 'You paid';

  @override
  String get swapActivityYouReceived => 'You received';

  @override
  String swapAddressRecipientDescription(String symbol) {
    return 'Your $symbol will be delivered to this address.';
  }

  @override
  String get swapAddressRecipientFieldLabel => 'Recipient';

  @override
  String swapAddressRecipientTitle(String symbol) {
    return '$symbol recipient address';
  }

  @override
  String swapAddressRefundDescription(String symbol, String chain) {
    return 'If the swap fails or the rate moves, you\'ll be refunded in $symbol on $chain, minus the fee.';
  }

  @override
  String get swapAddressRememberRecipient =>
      'Remember this address for recipients';

  @override
  String get swapAddressRememberRefund => 'Remember this address for refunds';

  @override
  String get swapAddressWaitServer => 'Choose a server';

  @override
  String get swapAddressWaitSync => 'Waiting for sync…';

  @override
  String get swapAssetSelectorEmpty => 'No tokens or chains found';

  @override
  String get swapAssetSelectorSearchHint => 'Search token or chain';

  @override
  String get swapAssetSelectorTitle => 'Select asset';

  @override
  String get swapComposerAddRecipientAddressEllipsis =>
      'Add recipient address...';

  @override
  String get swapComposerAddRefundAddressEllipsis => 'Add refund address...';

  @override
  String swapComposerMaxAmount(String amount) {
    return 'Max: $amount';
  }

  @override
  String get swapComposerYouReceive => 'You receive';

  @override
  String get swapConfidentialLabel => 'Confidential';

  @override
  String get swapConfidentialNoExplorerPay =>
      'Confidential payments hide the link between deposit and payout, so NEAR Intents explorer links aren\'t available.';

  @override
  String get swapConfidentialNoExplorerSwap =>
      'Confidential swaps hide the link between deposit and payout, so NEAR Intents explorer links aren\'t available.';

  @override
  String get swapConfidentialRouteTooltip =>
      'Your deposit and payout can\'t be matched on NEAR Intents or found in its explorer. Both still show on their own chains.';

  @override
  String get swapConfidentialSettingDescription =>
      'Hides the link between your deposit and payout on NEAR Intents.';

  @override
  String get swapContactAlreadyInAddressBook => 'Already in your address book';

  @override
  String get swapContactAlreadySaved => 'Already in your contacts';

  @override
  String get swapDepositAmountCopiedDesktop => 'Amount Copied';

  @override
  String get swapDepositAmountCopiedMobile => 'Amount copied';

  @override
  String get swapDepositAmountToDeposit => 'Amount to deposit';

  @override
  String get swapDepositChecking => 'Checking';

  @override
  String get swapDepositDoneDesktop => 'I\'ve deposited';

  @override
  String get swapDepositDoneMobile => 'I’ve deposited tokens';

  @override
  String swapDepositHoursMany(int count) {
    return '${count}hrs';
  }

  @override
  String get swapDepositMemoCopied => 'Memo copied';

  @override
  String swapDepositMinutesMany(int count) {
    return '${count}mins';
  }

  @override
  String get swapDepositOneTimeAddress => 'One-time address';

  @override
  String get swapDepositPrivateGuidance =>
      'Use this wallet to receive refunds.';

  @override
  String get swapDepositRecoveryHelp => 'What if I deposit incorrectly?';

  @override
  String get swapDepositRecoveryIntro =>
      'Sending the wrong token or using a different network may prevent your deposit from being credited.';

  @override
  String get swapDepositRecoveryPolicy =>
      'NEAR Intents does not consider recovery requests for incorrect deposits worth less than \$300 at the time of transfer. For amounts of \$300 or more, NEAR Intents decides whether to help recover the funds on a case-by-case basis.';

  @override
  String get swapDepositRecoveryTitle => 'Incorrect deposits';

  @override
  String swapDepositSendOnly(String symbol, String chain) {
    return 'Send only $symbol on $chain';
  }

  @override
  String get swapDepositTimeoutBody =>
      'This deposit address is no longer valid.\nPlease, start another swap transaction.';

  @override
  String get swapDepositTimeoutClaimedBody =>
      'Your deposit wasn’t detected in time.\nIf it arrives late, NEAR may try to refund it to your refund address.';

  @override
  String get swapDepositTitle => 'Deposit tokens';

  @override
  String get swapDepositWithin => 'Deposit within';

  @override
  String get swapDepositZecButton => 'Deposit ZEC';

  @override
  String get swapFailureAmountPrecision =>
      'Amount has too many decimal places.\nUse fewer decimals and try again.';

  @override
  String get swapFailureAmountTooLowPay =>
      'Amount is too low for this payment.\nTry a larger amount.';

  @override
  String get swapFailureAmountTooLowSwap =>
      'Amount is too low for this swap.\nTry a larger amount.';

  @override
  String get swapFailureAssetUnavailable =>
      'This asset is not available for swap right now.\nChoose another asset or try again later.';

  @override
  String get swapFailureDepositNotIndexed =>
      'Deposit is not indexed yet.\nCheck again in a few minutes.';

  @override
  String get swapFailureDepositRejected =>
      'Couldn’t submit this transaction hash.\nCheck it and try again.';

  @override
  String get swapFailureDepositSubmitFailed =>
      'Deposit status could not be submitted.\nTry again later.';

  @override
  String get swapFailureNoQuote =>
      'No quote is available for this route or amount.\nAdjust the amount, slippage, or asset and try again.';

  @override
  String get swapFailurePricesUnavailable =>
      'Prices could not be loaded.\nCheck your network or VPN.';

  @override
  String get swapFailureQuoteTimeout =>
      'Quote request timed out.\nCheck your connection and try again.';

  @override
  String get swapFailureQuoteUnavailable =>
      'Quote is unavailable right now.\nTry again later.';

  @override
  String get swapFailureQuoteUnverified =>
      'Quote response could not be verified.\nTry again later.';

  @override
  String get swapFailureRefreshFailed =>
      'Could not refresh swap status.\nTry again later.';

  @override
  String get swapFailureRequestTimeout =>
      'Request timed out.\nCheck your connection and try again.';

  @override
  String get swapFailureResponseUnverified =>
      'Swap response could not be verified.\nTry again later.';

  @override
  String get swapFailureRouteRejected =>
      'This route or address was rejected.\nEdit the details and request a new quote.';

  @override
  String get swapFailureServiceUnavailable =>
      'Swap service is temporarily unavailable.\nTry again later.';

  @override
  String get swapFailureStartFailed =>
      'Swap could not be started.\nTry again later.';

  @override
  String get swapFailureStatusAssetUnsupported =>
      'Swap status uses an unsupported asset pair.\nDo not resend funds. Try again later.';

  @override
  String get swapFailureStatusAutoRefresh =>
      'We couldn\'t refresh the latest status.\nWe\'ll keep trying and update this screen automatically.';

  @override
  String get swapFailureStillProcessing =>
      'Swap service is still processing.\nWait a moment and try again.';

  @override
  String get swapFailureTokensUnavailable =>
      'Swap tokens could not be loaded.\nTry again later.';

  @override
  String get swapFailureTorBlockedPay =>
      'Pay is unavailable over Tor because the service blocked this connection.\nTurn off Tor in Settings to pay.';

  @override
  String get swapFailureTorBlockedSwap =>
      'Swap is unavailable over Tor because the service blocked this connection.\nTurn off Tor in Settings to use swap.';

  @override
  String get swapFailureZecDepositFunding =>
      'Not enough spendable ZEC to cover this swap and its network fee.\nTry a smaller amount or use Max.';

  @override
  String get swapFailureZecDepositIronwoodFunding =>
      'Private swaps use Ironwood ZEC only, which can\'t cover this swap and its network fee.\nMove funds to Ironwood or try a smaller amount.';

  @override
  String get swapFailureZecDepositIronwoodFundingPay =>
      'Private payments use Ironwood ZEC only, which can\'t cover this payment and its network fee.\nMove funds to Ironwood or try a smaller amount.';

  @override
  String get swapFailureZecDepositPreflight =>
      'ZEC deposit could not be prepared.\nCheck your balance and try again.';

  @override
  String get swapFailureZecDepositSendFailed =>
      'ZEC deposit could not be sent.\nTry again later.';

  @override
  String get swapFindingPayout => 'Finding your ZEC…';

  @override
  String swapIronwoodOnlyShortfall(String amount) {
    return 'Private swaps use Ironwood ZEC only. You have $amount there.';
  }

  @override
  String get swapKeystoneBroadcastFailed =>
      'Transaction could not be broadcast.';

  @override
  String get swapKeystoneBroadcastingTitle => 'Broadcasting ZEC deposit';

  @override
  String get swapKeystoneFailedTitle => 'Keystone signing failed';

  @override
  String get swapKeystoneFinalizing => 'Broadcasting ZEC deposit...';

  @override
  String get swapKeystoneIncomplete =>
      'ZEC deposit signing could not be completed.';

  @override
  String get swapKeystoneNoTex => 'Keystone does not support TEX sends yet.';

  @override
  String get swapKeystoneScanCaption =>
      'Scan the QR code on your Keystone to finish the ZEC deposit';

  @override
  String get swapKeystoneSignTitle => 'Sign ZEC deposit on Keystone';

  @override
  String get swapKeystoneStatusUncertain =>
      'The transaction status is uncertain. Refresh activity before trying again.';

  @override
  String get swapLedgerBackToActivity => 'Back to activity';

  @override
  String get swapLedgerBroadcastFailed =>
      'The ZEC deposit could not be broadcast.';

  @override
  String get swapLedgerDeclined =>
      'The ZEC deposit was rejected on your Ledger.';

  @override
  String get swapLedgerMessageBackground =>
      'Vizor is already finishing this transaction in the background.';

  @override
  String get swapLedgerMessageExpired =>
      'The transaction expired before it was sent. Vizor still needs to release its reserved funds.';

  @override
  String get swapLedgerMessageSentNotSaved =>
      'The transaction was sent, but Vizor could not finish saving it.';

  @override
  String get swapLedgerMessageUncertain =>
      'Vizor could not confirm whether the transaction was sent, and still needs to save its status.';

  @override
  String get swapLedgerRetryCleanup => 'Retry cleanup';

  @override
  String get swapLedgerSigningIncomplete =>
      'Ledger signing could not be completed.';

  @override
  String get swapLedgerStatusCleanup => 'Cleanup needed';

  @override
  String get swapLedgerStatusSaving => 'Saving transaction';

  @override
  String get swapLedgerTitlePending => 'Transaction status pending';

  @override
  String get swapLedgerTitleRecovery => 'Transaction recovery in progress';

  @override
  String get swapLedgerTitleSent => 'Transaction sent';

  @override
  String get swapNoticeAccountChanged =>
      'Active account changed. Review the quote again before starting.';

  @override
  String get swapNoticeAffectedNetworks => 'Affected networks';

  @override
  String get swapNoticeAllChains => 'All chains';

  @override
  String get swapNoticeBroadcastNotStored =>
      'The transaction reached the network, but Vizor could not store it locally. Do not try again until sync or an explorer confirms the latest status.';

  @override
  String get swapNoticeBroadcastPartial =>
      'Some deposit transactions may have reached the network. Check activity before trying again.';

  @override
  String get swapNoticeBroadcastPending =>
      'The deposit was created locally but could not be broadcast. Check activity before trying again.';

  @override
  String get swapNoticeBroadcastUncertain =>
      'The deposit status is uncertain. Check activity before trying again.';

  @override
  String get swapNoticeBroadcastUnknown =>
      'The transaction may have reached the network, but confirmation timed out. Check activity before trying again.';

  @override
  String get swapNoticeCloseLabel => 'Close service notice';

  @override
  String get swapNoticeDepositIntentMissing =>
      'ZEC deposit was broadcast, but the saved swap intent was not found. Copy the transaction hash before leaving this screen.';

  @override
  String swapNoticeExpectedEnd(String time) {
    return 'Expected end: $time';
  }

  @override
  String get swapNoticeListOfMaintenance => 'Networks under maintenance';

  @override
  String get swapNoticeMaintenanceIntro => 'NEAR Intents is under maintenance.';

  @override
  String get swapNoticeMaintenanceTitle => 'Maintenance notice';

  @override
  String swapNoticeMaintenanceWindow(String networks) {
    return 'Maintenance window: $networks';
  }

  @override
  String get swapNoticeNearSwapPrivacyUnknown =>
      'Vizor couldn\'t read Enhance swap privacy. Set it again in Settings.';

  @override
  String get swapNoticeNoConfidentialQuoteForAmount =>
      'No confidential quote for this amount';

  @override
  String get swapNoticeNoQuoteForAmount => 'No quote for this amount';

  @override
  String get swapNoticeOk => 'Ok';

  @override
  String get swapNoticePaymentsMayFail => 'Payments may not work right now.';

  @override
  String get swapNoticePrivateReceiveAddressLimit =>
      'Too many swaps are waiting. Try again after one finishes or expires.';

  @override
  String get swapNoticePrivateReceiveAddressPreparationFailed =>
      'Could not prepare a fresh wallet receive address. Try again after wallet sync.';

  @override
  String get swapNoticePrivateReceiveAddressPreparing =>
      'Preparing a private swap address. Try again in a moment.';

  @override
  String get swapNoticePrivateReceiveAddressStale =>
      'This swap address is no longer available. Request a new quote.';

  @override
  String get swapNoticePrivateReceiveAddressUnavailable =>
      'Private swaps aren\'t available right now. Try again in a few minutes.';

  @override
  String get swapNoticeReceiveAddressUnavailable =>
      'Could not prepare a fresh wallet receive address. Retry after wallet sync or close older pending swaps before requesting a new quote.';

  @override
  String get swapNoticeServiceTitle => 'Service notice';

  @override
  String swapNoticeStart(String time) {
    return 'Start: $time';
  }

  @override
  String get swapNoticeStartNotFinished =>
      'Vizor couldn\'t confirm this swap started. Check whether you already sent its deposit before starting another.';

  @override
  String get swapNoticeStatusPage => 'NEAR Intents status page';

  @override
  String get swapNoticeSwapsMayFail => 'Swaps may not work right now.';

  @override
  String get swapOneTimeAddressLabel => 'One-time address';

  @override
  String get swapOneTimeAddressPayoutExplanation =>
      'A one-time Zcash address for this swap. Even a future quantum computer can\'t tie it to your wallet.';

  @override
  String get swapOneTimeAddressPreparing => 'Preparing address…';

  @override
  String get swapOneTimeAddressPreparingExplanation =>
      'Vizor is checking this address\'s history before using it. This can take a few minutes.';

  @override
  String get swapOneTimeAddressPreparingSemantics =>
      'Preparing one-time address';

  @override
  String get swapOneTimeAddressRefundExplanation =>
      'If this swap is refunded, the ZEC comes back to a one-time Zcash address. Even a future quantum computer can\'t tie it to your wallet.';

  @override
  String get swapOneTimeRefundAddressLabel => 'One-time refund address';

  @override
  String get swapPageTitle => 'Swap';

  @override
  String get swapPanelDepositChecking => 'Checking ZEC deposit';

  @override
  String get swapPanelDepositSent => 'ZEC deposit sent';

  @override
  String get swapPanelLoadFailedBody =>
      'Return to Activity and select a saved swap.';

  @override
  String get swapPanelLoadFailedTitle =>
      'Couldn\'t load this swap. Try again or pull to refresh.';

  @override
  String swapPanelRecipientTo(String recipient) {
    return 'To: $recipient';
  }

  @override
  String get swapPayStatusConvertedFrom => 'Converted from';

  @override
  String get swapPayStatusNewAddress => 'New address';

  @override
  String get swapPayStatusSourceAmount => 'Source amount';

  @override
  String get swapPayoutUpdateRequired =>
      'Update Vizor to keep checking this swap\'s payout. Your funds are safe.';

  @override
  String get swapPoweredByLabel => 'Powered by';

  @override
  String get swapQuoteErrorViewSwaps => 'View swaps';

  @override
  String swapQuoteExpiresAt(String time) {
    return 'Expires $time';
  }

  @override
  String get swapQuoteExpiryPending => 'Quote expiry pending';

  @override
  String get swapQuoteRatePending => 'Rate pending';

  @override
  String get swapRecoveryUpdateRequired =>
      'Update Vizor to keep using private swaps.';

  @override
  String get swapRefundUpdateRequired =>
      'Update Vizor to keep checking this swap\'s refund. Your funds are safe.';

  @override
  String get swapReviewBackPay => 'Pay';

  @override
  String get swapReviewConfirmAndSwap => 'Confirm & swap';

  @override
  String get swapReviewConfirmPaymentTitle => 'Confirm payment';

  @override
  String get swapReviewConfirmSwap => 'Confirm swap';

  @override
  String swapReviewFromAddress(String address) {
    return 'From: $address';
  }

  @override
  String get swapReviewInsufficientZecSwap =>
      'You don\'t have enough ZEC for this swap. Try a smaller amount.';

  @override
  String swapReviewPayAmount(String amount) {
    return 'Pay $amount';
  }

  @override
  String get swapReviewQuoteExpired =>
      'Quote expired. Review again for an updated rate.';

  @override
  String get swapReviewQuoteHolds => 'Quote holds';

  @override
  String get swapReviewQuoteInactive => 'This quote is no longer active.';

  @override
  String get swapReviewReturnToSwap => 'Return to swap';

  @override
  String get swapReviewReviewAgain => 'Review again';

  @override
  String get swapReviewStartingLockingQuote => 'Locking quote';

  @override
  String get swapReviewStartingSending => 'Sending';

  @override
  String swapReviewToAddress(String address) {
    return 'To: $address';
  }

  @override
  String get swapSettingsTitlePay => 'Payment settings';

  @override
  String get swapSettingsTitleSwap => 'Swap settings';

  @override
  String get swapSignPayment => 'Sign payment';

  @override
  String get swapSignZecDeposit => 'Sign ZEC deposit';

  @override
  String get swapSignerUnavailable => 'This account’s signer is unavailable.';

  @override
  String get swapSlippageCustom => 'Custom';

  @override
  String get swapSlippageCustomValueSemantics =>
      'Custom slippage tolerance, percent';

  @override
  String get swapSlippageDecrease => 'Decrease slippage';

  @override
  String get swapSlippageDescriptionPay =>
      'Allows this much extra ZEC for quote movement before execution fails. Network fees are separate.';

  @override
  String get swapSlippageDescriptionSwap =>
      'Sets the maximum rate change you\'ll accept. Network fees are separate.';

  @override
  String get swapSlippageIncrease => 'Increase slippage';

  @override
  String swapSlippagePresetSemantics(String value) {
    return '$value slippage';
  }

  @override
  String get swapSlippageRangeError => 'Slippage must be 0.1 - 5%';

  @override
  String get swapSlippageTitle => 'Slippage';

  @override
  String get swapSlippageValueSemantics => 'Slippage tolerance, percent';

  @override
  String get swapStartPending => 'Starting swap…';

  @override
  String get swapStatusBadgeNeedsAttention => 'Needs attention';

  @override
  String get swapStatusDetailsTab => 'Transaction details';

  @override
  String get swapStatusRowLabel => 'Status';

  @override
  String get swapSupportConfidentialRoute => 'Route: Confidential';

  @override
  String get swapSupportCopyAction => 'Copy deposit details';

  @override
  String get swapSupportCopyFailed => 'Couldn’t copy the details. Try again.';

  @override
  String swapSupportDetails(
    String status,
    String address,
    String txHash,
    String routeDetails,
  ) {
    return 'Could you check this transaction and its refund status?\n\nProvider status: $status\nDeposit address: $address\nDeposit transaction: $txHash\n$routeDetails';
  }

  @override
  String get swapSupportDetailsCopied => 'Deposit details copied';

  @override
  String get swapSupportDirectHelp =>
      'If you still need help, copy the deposit details and paste them into an email to the address below.';

  @override
  String get swapSupportEmailCopied => 'Support email copied';

  @override
  String get swapSupportEmailCopyFailed =>
      'Couldn’t copy the email address. Try again.';

  @override
  String get swapSupportExpiredBody =>
      'Check the transaction in the wallet you sent from. If your deposit arrived late, NEAR may try to refund it to your refund address.';

  @override
  String get swapSupportExpiredPrompt => 'Sent a deposit?';

  @override
  String get swapSupportExpiredTitle => 'Check your deposit';

  @override
  String swapSupportExplorer(String explorer) {
    return 'Explorer: $explorer';
  }

  @override
  String get swapSupportFailedBody =>
      'Check the refund address in your transaction details.';

  @override
  String get swapSupportFailedPrompt => 'No refund yet?';

  @override
  String get swapSupportFailedTitle => 'Check your refund';

  @override
  String get swapSwitchDirection => 'Switch swap direction';

  @override
  String get swapTimeoutBody => 'Please, start another swap transaction.';

  @override
  String get swapTimeoutClaimedBody =>
      'If it arrives late, NEAR may try to refund it to your refund address.';

  @override
  String get swapTimeoutClaimedHeadline =>
      'Your deposit wasn’t detected in time';

  @override
  String get swapTimeoutGetHelp => 'Get help';

  @override
  String get swapTimeoutHeadline => 'This deposit address is no longer valid';

  @override
  String get swapTimeoutRestart => 'Restart swap';

  @override
  String get swapViewOnNearIntents => 'View on NEAR Intents';

  @override
  String get syncCatchingUp => 'Syncing…';

  @override
  String syncCatchingUpAtBlock(String height) {
    return 'Syncing at block $height';
  }

  @override
  String get syncCatchingUpSemantics => 'Syncing';

  @override
  String get syncCheckingBalance => 'Checking balance…';

  @override
  String syncCheckingPercentSemantics(String percent) {
    return '$percent% checking';
  }

  @override
  String syncCheckingProgress(String percent) {
    return '$percent% checking';
  }

  @override
  String get syncConnectingToTor => 'Connecting to Tor…';

  @override
  String get syncConnectingToTorSemantics => 'Connecting to Tor';

  @override
  String get syncErrorChainRecovery => 'Chain recovery';

  @override
  String get syncErrorData => 'Data error';

  @override
  String get syncErrorEndpoint => 'Endpoint error';

  @override
  String get syncErrorNetwork => 'Network error';

  @override
  String get syncErrorPrivateLookup => 'Private lookup';

  @override
  String get syncErrorUnknown => 'Unknown error';

  @override
  String get syncErrorWalletData => 'Wallet data error';

  @override
  String get syncErrorWalletDataBusy => 'Wallet data busy';

  @override
  String syncFailed(String reason) {
    return 'Syncing failed. $reason...';
  }

  @override
  String syncFailedSemantics(String reason) {
    return 'Syncing failed. $reason';
  }

  @override
  String get syncFailureChainRecovery =>
      'The chain changed while syncing. We\'ll keep trying to recover.';

  @override
  String get syncFailureDatabaseBusy =>
      'Wallet data is busy. We\'ll try syncing again automatically.';

  @override
  String get syncFailureDatabaseFatal =>
      'Wallet data could not be read. Restart the app and retry sync.';

  @override
  String get syncFailureEndpoint =>
      'Cannot reach the configured Zcash endpoint. Check your endpoint settings.';

  @override
  String get syncFailureNetwork =>
      'Network connection lost. We\'ll keep trying automatically.';

  @override
  String get syncFailureParse =>
      'Sync data could not be processed. Retry sync or check your endpoint.';

  @override
  String get syncFailurePrivateStatus =>
      'Private transaction lookup couldn\'t determine a transaction\'s status. Turn off experimental private queries in Settings to continue syncing.';

  @override
  String get syncFailureTor =>
      'Tor couldn\'t connect. Retry, or turn Tor off in Settings.';

  @override
  String get syncFailureUnknown => 'Sync failed. Retry sync to continue.';

  @override
  String get syncPartiallySynced => 'Partially synced';

  @override
  String get syncPaymentWarning => 'Some payments may be missing.';

  @override
  String get syncSwapWarning => 'A swap payment or refund may be missing.';

  @override
  String get syncSynced => 'Synced';

  @override
  String syncSyncedAtBlock(String height) {
    return 'Synced at block $height';
  }

  @override
  String syncSyncingPercentSemantics(String percent) {
    return '$percent% Syncing';
  }

  @override
  String syncSyncingProgress(String percent) {
    return '$percent% Syncing…';
  }

  @override
  String get syncTorFailed => 'Tor couldn\'t connect...';

  @override
  String get syncTorFailedSemantics => 'Tor couldn\'t connect';

  @override
  String get syncTransparentWarning => 'Transparent payments may be missing.';

  @override
  String get syncVizorSynced => 'Vizor is synced';

  @override
  String get transparentLedgerNeedsNewerBuild =>
      'This wallet needs a newer version of Vizor to use its transparent funds.';

  @override
  String get transparentRecoveryIncomplete =>
      'Transparent funds are unavailable until private recovery completes.';

  @override
  String get txFeeHelpTooltip =>
      'Fee paid to the Zcash network to process this transaction.';

  @override
  String get txFeeInfoDescription =>
      'The network fee is set by the Zcash protocol (ZIP 317) based on the transaction size. Vizor adds no extra fee.';

  @override
  String get txFeeInfoTitle => 'Tx fee';

  @override
  String get unknownQuantumSafeAddress => 'Unknown post-quantum address';

  @override
  String get updateFailedMessage => 'Couldn\'t complete the update. Try again.';

  @override
  String get updateRestart => 'Restart';

  @override
  String get vaultAddQuantumSafe => 'Add Quantum-Safe';

  @override
  String get vaultAddQuantumSafeHint =>
      'Vizor can then show this account\'s Quantum-Safe address and find payments to it.';

  @override
  String get vaultAddingSection => 'Adding';

  @override
  String get vaultAllowCameraAccessInSettingsThenTry =>
      'Allow camera access in Settings, then try again.';

  @override
  String get vaultAnimatedVaultSigningRequestQR =>
      'Animated Vizor Vault signing request QR';

  @override
  String get vaultBackToReview => 'Back to review';

  @override
  String get vaultBetaEnabled => 'Vizor Vault beta enabled.';

  @override
  String get vaultCameraAccessIsOff => 'Camera access is off';

  @override
  String get vaultCameraCleanupFailedCloseAndReopenVizor =>
      'Camera cleanup failed. Close and reopen Vizor.';

  @override
  String get vaultCameraPermissionHint =>
      'Allow camera access if prompted. Vizor needs it to scan the signed QR.';

  @override
  String get vaultCheckScreenTimeOrDeviceManagementSettings =>
      'Check Screen Time or device management settings.';

  @override
  String get vaultCheckThatACameraIsConnectedAnd =>
      'Check that a camera is connected and not in use, then try again.';

  @override
  String get vaultCheckWhatVizorCanSee => 'Check what Vizor can see';

  @override
  String get vaultChooseANameAndPictureForThis =>
      'Choose a name and picture for this Vizor device.';

  @override
  String get vaultCloseOtherAppsUsingTheCameraThen =>
      'Close other apps using the camera, then try again.';

  @override
  String get vaultConfirmWithVizorVault => 'Confirm with Vault';

  @override
  String get vaultConnectVizorVault => 'Connect Vizor Vault';

  @override
  String get vaultConnectedSection => 'Connected';

  @override
  String get vaultConnectingAccount => 'Connecting account...';

  @override
  String get vaultCouldNotCheckThisAccountStartA =>
      'Could not check this account. Start a new scan.';

  @override
  String get vaultCouldNotConnectThisAccountTryAgain =>
      'Could not connect this account. Try again.';

  @override
  String get vaultCouldNotFinishThePreviousScanTry =>
      'Could not finish the previous scan. Try again to close it.';

  @override
  String get vaultCouldNotOpenTheAccountTryAgain =>
      'Could not open the account. Try again.';

  @override
  String get vaultCouldNotReadThisAccountQRStart =>
      'Could not read this account QR. Start a new scan.';

  @override
  String get vaultCouldNotReadThisResponseTryAgain =>
      'Could not read this response. Try again to start a new scan.';

  @override
  String get vaultCouldNotScanThisAccountTryAgain =>
      'Could not scan this account. Try again.';

  @override
  String get vaultCouldNotShowTheSigningRequestGo =>
      'Could not show the signing request. Go back and try again.';

  @override
  String get vaultCouldNotStartScanningTryAgain =>
      'Could not start scanning. Try again.';

  @override
  String get vaultCouldNotStartTheScannerTryAgain =>
      'Could not start the scanner. Try again.';

  @override
  String get vaultDesktopRequestHint =>
      'Scan this QR with Vizor Vault. Review the details on your phone before signing.';

  @override
  String get vaultDesktopRequestTitle => 'Sign on your phone';

  @override
  String get vaultDesktopResponseAction => 'Scan signed QR';

  @override
  String get vaultDesktopResponseHint =>
      'Hold your phone up to this computer’s camera until the scan finishes.';

  @override
  String get vaultDesktopResponseTitle => 'Scan the signed QR';

  @override
  String vaultExistingHardwareAccount(String device) {
    return 'This account is connected through $device. You can’t also connect it through Vizor Vault.';
  }

  @override
  String get vaultExistingSoftwareAccount =>
      'This is a software account. You can’t also connect it through Vizor Vault.';

  @override
  String get vaultFoundSeeBody => 'Balance, activity and messages';

  @override
  String get vaultFoundSeeTitle => 'Vizor can see';

  @override
  String get vaultFoundSendBody => 'You approve every payment there';

  @override
  String get vaultFoundSendTitle => 'Only Vizor Vault can send';

  @override
  String get vaultFoundTitle => 'Vault found';

  @override
  String get vaultIntroQuantumSafeStep =>
      'Keep Shielded + Quantum-Safe keys selected or choose Shielded only. Tap Show QR.';

  @override
  String get vaultKeysStayOnAnotherPhone => 'Keys stay on another phone.';

  @override
  String get vaultNameInVizor => 'Name in Vizor';

  @override
  String get vaultNameThisAccountInVizor => 'Name this account in Vizor';

  @override
  String get vaultOnVizorVault => 'On Vizor Vault';

  @override
  String get vaultOnVizorVaultOpenConnectAWallet =>
      'On Vizor Vault, open Connect wallet, then scan that QR.';

  @override
  String get vaultOpenAccount => 'Open account';

  @override
  String get vaultPaymentRequestTooLarge =>
      'This payment is too large for one QR request. Go back and try a smaller amount.';

  @override
  String get vaultPaymentRequestTooLargeTitle => 'QR request too large';

  @override
  String get vaultPrepareYourVizorVault => 'Prepare your Vizor Vault';

  @override
  String get vaultPreparingCamera => 'Preparing camera…';

  @override
  String get vaultQrLowDensity => 'Low density';

  @override
  String get vaultQrNextFrame => 'Next frame';

  @override
  String get vaultQrPause => 'Pause playback';

  @override
  String get vaultQrPlay => 'Resume playback';

  @override
  String get vaultQrPreviousFrame => 'Previous frame';

  @override
  String get vaultQuantumSafeAccountMismatch =>
      'This QR is for a different account. Scan the QR for this Vault account.';

  @override
  String get vaultQuantumSafeAdded => 'Quantum-Safe added';

  @override
  String get vaultQuantumSafeKeysDiffer =>
      'This QR\'s Quantum-Safe keys don\'t match this account in Vizor.';

  @override
  String get vaultQuantumSafeLabel => 'Quantum-Safe';

  @override
  String get vaultQuantumSafeLaterHint =>
      'You can add Quantum-Safe later from Receive.';

  @override
  String get vaultQuantumSafePublic =>
      'Payments to Quantum-Safe addresses are public on chain.';

  @override
  String get vaultResponseExpired =>
      'This payment expired. The signed response was discarded. Signing again with the same funds can link the two transactions.';

  @override
  String get vaultScanAccountQR => 'Scan Account QR';

  @override
  String get vaultScanTheAccountQR => 'Scan the account QR';

  @override
  String get vaultScanTheAccountQROnVizorVault =>
      'Scan the account QR on Vizor Vault.';

  @override
  String get vaultScanTheQROnVizorVault =>
      'Point this camera at the signed QR shown in Vizor Vault.';

  @override
  String get vaultScanTheSignedResponse => 'Scan the signed response';

  @override
  String get vaultScanTheVizorVaultAccountQR =>
      'Scan the Vizor Vault account QR';

  @override
  String get vaultScanWithVizorVault => 'Scan with Vizor Vault';

  @override
  String get vaultScanningPausedStartANewScan =>
      'Scanning paused. Start a new scan.';

  @override
  String get vaultScanningStoppedStartANewScan =>
      'Scanning stopped. Start a new scan.';

  @override
  String get vaultSelectCamera => 'Select camera';

  @override
  String get vaultShieldedKeysLabel => 'Post-quantum shielded keys';

  @override
  String get vaultSignerTransactionSigningIsNotAvailable =>
      'Vizor Vault cannot sign this transaction.';

  @override
  String get vaultStartNewScan => 'Start new scan';

  @override
  String get vaultTapConnectAWalletApp => 'Tap Connect wallet.';

  @override
  String get vaultTheNetworkChangedScanTheAccountQR =>
      'The network changed. Scan the account QR on Vizor Vault again.';

  @override
  String get vaultThisAccountIsAlreadyInVizor =>
      'This account is already in Vizor.';

  @override
  String get vaultThisAccountSSignerIsUnavailable =>
      'This account’s signer is unavailable.';

  @override
  String get vaultThisQRExceedsTheAccountScanLimit =>
      'This QR exceeds the account scan limit. Start a new scan.';

  @override
  String get vaultThisWalletNetworkDoesNotSupportVizor =>
      'This wallet network does not support Vizor Vault.';

  @override
  String get vaultUpdateKeysAction => 'Update keys';

  @override
  String get vaultUpdateKeysHint =>
      'Updates this account in place so you can receive at your new address and upgrade old funds.';

  @override
  String get vaultUpdateKeysTitle => 'Update Vault keys';

  @override
  String get vaultUpdateVizorToReadThisQR => 'Update Vizor to read this QR.';

  @override
  String get vaultUpdatingSection => 'Updating';

  @override
  String get vaultUseTheSameNetworkInVizorAnd =>
      'Use the same network in Vizor and Vizor Vault, then scan again.';

  @override
  String get vaultVizorGetsViewingAccessToThisAccount =>
      'Vizor gets viewing access to this account\'s activity, amounts and memos. Signing keys stay in Vizor Vault.';

  @override
  String get vaultVizorVaultWillShowTheSameTransaction =>
      'Use Vizor Vault to scan this QR. Check the payment details there before signing.';

  @override
  String get vaultWaitingForTheAccountQR => 'Waiting for the account QR';

  @override
  String get vaultZcashTestnet => 'Zcash testnet';

  @override
  String get votingActionRetryEligibility => 'Retry eligibility';

  @override
  String get votingActionReview => 'Review';

  @override
  String get votingActionReviewAnswers => 'Review answers';

  @override
  String get votingActionUnavailable => 'Unavailable';

  @override
  String get votingActionViewResults => 'View results';

  @override
  String get votingActive => 'Voting active';

  @override
  String get votingAlreadyUsedNotice =>
      'These funds were already used for this round. Voting cannot be restarted on this device.';

  @override
  String get votingAutoAdvanceSemantics =>
      'Moving to the next unanswered question';

  @override
  String get votingBallotCasting => 'Casting votes';

  @override
  String get votingBallotConfirmed => 'Your votes have been confirmed';

  @override
  String get votingBallotDelivered =>
      'Votes delivered. You can safely close Vizor';

  @override
  String get votingBallotDelivering => 'Delivering your responses';

  @override
  String get votingBallotEndedUnconfirmed =>
      'Voting ended with some responses still unconfirmed';

  @override
  String get votingBallotPreparing => 'Preparing your ballot';

  @override
  String get votingBallotReplicating =>
      'Servers received your votes. Keep Vizor open to finish delivery';

  @override
  String get votingBallotWaitingChain => 'Waiting for chain confirmation';

  @override
  String votingBundleCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count voting bundles',
      one: '1 voting bundle',
    );
    return '$_temp0';
  }

  @override
  String votingBundleOf(int number, int total) {
    return 'Bundle $number of $total';
  }

  @override
  String votingChoiceFallback(int number) {
    return 'Choice $number';
  }

  @override
  String get votingConfigAddCustomSource => 'Add custom source';

  @override
  String get votingConfigChecksumFormat =>
      'The checksum must be 64 lowercase hex characters.';

  @override
  String get votingConfigChecksumKeyEncoded =>
      'Write the checksum parameter name as checksum, without encoding.';

  @override
  String get votingConfigChecksumPrefix =>
      'The checksum must start with sha256:.';

  @override
  String get votingConfigChecksumRepeated =>
      'Include the checksum parameter only once.';

  @override
  String get votingConfigChecksumRequired =>
      'Add a checksum parameter to the URL.';

  @override
  String get votingConfigCloseSettings => 'Close voting config settings';

  @override
  String get votingConfigCopyUrl => 'Copy source URL';

  @override
  String get votingConfigCustomSource => 'Custom source';

  @override
  String get votingConfigDeleteSaved => 'Delete saved source';

  @override
  String get votingConfigDuplicate => 'This source URL is already added.';

  @override
  String get votingConfigEditCustomSource => 'Edit custom source';

  @override
  String votingConfigEditNamed(String name) {
    return 'Edit $name';
  }

  @override
  String get votingConfigEditSaved => 'Edit saved source';

  @override
  String get votingConfigEnterTitleAndUrl => 'Enter a title and source URL.';

  @override
  String get votingConfigFieldStaticUrl => 'Static config URL';

  @override
  String get votingConfigFieldTitle => 'Title';

  @override
  String get votingConfigLoadFailed =>
      'Couldn\'t load voting config from that source.';

  @override
  String get votingConfigMobileFieldUrl => 'Source URL';

  @override
  String get votingConfigMobileIntro =>
      'Choose where Vizor gets authenticated voting rounds.';

  @override
  String get votingConfigMobileSave => 'Save source';

  @override
  String get votingConfigMobileTestRoundsHint =>
      'Include authenticated rounds marked [TEST].';

  @override
  String get votingConfigMobileTitle => 'Vote config';

  @override
  String get votingConfigMobileUpdateFailed =>
      'Couldn\'t update voting config. Check the source and try again.';

  @override
  String get votingConfigSaving => 'Saving...';

  @override
  String get votingConfigSettings => 'Voting config settings';

  @override
  String get votingConfigSettingsLoadFailed =>
      'Couldn\'t load voting config settings.';

  @override
  String get votingConfigShowTestRounds => 'Show test rounds';

  @override
  String get votingConfigShowTestRoundsHint =>
      'Display authenticated rounds whose titles begin with [TEST].';

  @override
  String get votingConfigSource => 'Source';

  @override
  String get votingConfigTestVisibilityFailed =>
      'Couldn\'t update the test round visibility setting.';

  @override
  String votingConfigTitleTooLong(int max) {
    return 'Title must be $max characters or less.';
  }

  @override
  String get votingConfigTooltip => 'Voting config';

  @override
  String get votingConfigUpdateFailed => 'Couldn\'t update voting config.';

  @override
  String get votingConfigUrlCopied => 'Source URL copied.';

  @override
  String get votingConfigUrlHasFragment =>
      'The URL must not include a fragment (#…).';

  @override
  String get votingConfigUrlHasUserInfo =>
      'The URL must not include a user name or password.';

  @override
  String get votingConfigUrlNotHttps => 'Use an HTTPS URL.';

  @override
  String get votingConfigValidating => 'Validating...';

  @override
  String get votingConfirmationCheckingEligibility =>
      'Checking voting eligibility for this account.';

  @override
  String get votingConfirmationConfirmedBody =>
      'Your vote was successfully published and cannot be changed.';

  @override
  String get votingConfirmationConfirmedTitle => 'Submission confirmed!';

  @override
  String get votingConfirmationEligibilityUnconfirmed =>
      'Voting eligibility has not been confirmed for this account.';

  @override
  String get votingConfirmationIncompleteTitle => 'Submission not complete';

  @override
  String votingConfirmationLoadFailed(String error) {
    return 'Couldn\'t load submission details: $error';
  }

  @override
  String get votingConfirmationNotCompleted =>
      'This account has not completed submission for this voting round.';

  @override
  String get votingConfirmationUpdateFailed =>
      'Couldn\'t update voting rounds. Try again.';

  @override
  String get votingConfirmationUpdatingRounds => 'Updating voting rounds...';

  @override
  String get votingContinueVoting => 'Continue voting';

  @override
  String votingDaysLeft(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: '$days days left',
      one: '1 day left',
      zero: 'Ends today',
    );
    return '$_temp0';
  }

  @override
  String get votingDetailLoadFailedTitle => 'Couldn\'t load voting round';

  @override
  String get votingDetailUnavailableBody =>
      'The selected voting round could not be loaded.';

  @override
  String get votingDetailUnavailableTitle => 'Voting round unavailable';

  @override
  String votingEnds(String date) {
    return 'Ends $date';
  }

  @override
  String get votingEnlargeQr => 'Enlarge QR';

  @override
  String get votingErrorChainCancelled => 'Chain submission was cancelled.';

  @override
  String get votingErrorChainNoUsableTransaction =>
      'Chain submission ended without a usable transaction.';

  @override
  String get votingErrorChainRecoveryPending =>
      'Chain submission recovery is still pending.';

  @override
  String get votingErrorChainRejected => 'Chain submission was rejected.';

  @override
  String get votingErrorChainSubmittedWithoutHash =>
      'Submission may have reached the chain, but no transaction hash was returned. Do not retry it.';

  @override
  String votingErrorDelegationFailed(String details) {
    return 'Delegation bundle processing failed: $details';
  }

  @override
  String get votingErrorHotkeyMissing =>
      'Voting hotkey is missing. Delegate this round before casting votes.';

  @override
  String get votingErrorImmediateShareExpired =>
      'The voting round ended before a helper confirmed the immediate share. Check the voting status before retrying.';

  @override
  String get votingErrorKeystoneAccountOnly =>
      'Keystone voting is only available for Keystone accounts.';

  @override
  String get votingErrorKeystoneHardwareOnly =>
      'Keystone voting is only available for hardware accounts.';

  @override
  String get votingErrorKeystoneInvalidSignature =>
      'Keystone returned an invalid voting signature. Scan the result for the QR shown here.';

  @override
  String get votingErrorKeystoneNoSignatures =>
      'Keystone returned no voting signatures. Scan the result again.';

  @override
  String get votingErrorKeystoneNoSigningRequest =>
      'No Keystone signing request is waiting for a signature.';

  @override
  String votingErrorKeystoneQrPrepareFailed(String reason) {
    return 'Failed to prepare Keystone voting QR: $reason';
  }

  @override
  String get votingErrorKeystoneResultMismatch =>
      'This Keystone result does not match the voting QR shown here. Scan the matching result and try again.';

  @override
  String get votingErrorKeystoneSignatureConflict =>
      'This Keystone result conflicts with a signature already saved for this voting request. Restart Keystone signing and scan the newly generated result.';

  @override
  String get votingErrorKeystoneSignatureMismatch =>
      'Keystone returned signatures that do not match this voting request. Scan the result for the QR shown here.';

  @override
  String get votingErrorKeystoneSignatureSaveFailed =>
      'Could not save the Keystone signatures. Scan the same Keystone result again.';

  @override
  String get votingErrorKeystoneSkipNeedsSignature =>
      'Sign at least one Keystone bundle before skipping the rest.';

  @override
  String get votingErrorLedgerCancelled =>
      'Ledger voting approval was cancelled.';

  @override
  String votingErrorLedgerLocked(String instruction) {
    return 'Unlock your Ledger. $instruction';
  }

  @override
  String get votingErrorLedgerNoPendingBundle =>
      'No Ledger voting bundle is waiting for approval.';

  @override
  String get votingErrorLedgerRejected =>
      'The vote signature was rejected on your Ledger. Retry to sign again.';

  @override
  String get votingErrorLedgerSignatureConflict =>
      'This Ledger signature conflicts with the signature already saved for this voting bundle.';

  @override
  String get votingErrorLedgerSignatureMismatch =>
      'Ledger returned a signature that doesn\'t match this vote. Retry to sign again.';

  @override
  String get votingErrorLedgerSignatureSaveFailed =>
      'Could not save the Ledger voting signature. Retry this bundle.';

  @override
  String votingErrorLedgerWrongApp(String instruction) {
    return '$instruction Then retry.';
  }

  @override
  String votingErrorMinimumWeight(String amount, String snapshot) {
    return 'Voting requires at least one eligible shielded note bundle with $amount at $snapshot. Switch to an eligible account to vote.';
  }

  @override
  String votingErrorMinimumWeightReason(String amount, String snapshot) {
    return 'Voting requires at least one eligible shielded note bundle with $amount at $snapshot';
  }

  @override
  String get votingErrorNoActiveAccount =>
      'No active account for voting session.';

  @override
  String votingErrorNoSpendableNotes(String snapshot) {
    return 'This account is not eligible for this voting round. It had no eligible shielded funds at $snapshot. Switch to an eligible account to vote.';
  }

  @override
  String votingErrorNoSpendableNotesReason(String snapshot) {
    return 'This account is not eligible for this voting round. It had no eligible shielded funds at $snapshot';
  }

  @override
  String get votingErrorNoVoteChosen =>
      'Choose at least one vote before submitting.';

  @override
  String get votingErrorPirEndpointResolveFailed =>
      'Failed to resolve PIR endpoint.';

  @override
  String get votingErrorPirEndpointUnresolved =>
      'PIR endpoint has not been resolved.';

  @override
  String get votingErrorRoundDetailsUnavailable =>
      'Voting round details are not available yet. Retry in a moment.';

  @override
  String get votingErrorRoundEndTimeUnavailable =>
      'Voting round end time is unavailable. Retry in a moment.';

  @override
  String get votingErrorSessionFailed => 'Voting session action failed.';

  @override
  String votingErrorSignBundleFirst(int bundle, String signer) {
    return 'Sign delegation bundle $bundle with $signer before submitting.';
  }

  @override
  String votingErrorSignBundlesFirst(String signer) {
    return 'Sign delegation bundles with $signer before submitting.';
  }

  @override
  String votingErrorSignerAccountOnly(String signer) {
    return '$signer voting is only available for matching hardware accounts.';
  }

  @override
  String get votingErrorSoftwareMnemonicRequired =>
      'Software delegation requires this account mnemonic. Unlock this account or switch to one with mnemonic access.';

  @override
  String votingErrorVoteCastingFailed(String details) {
    return 'Vote casting failed: $details';
  }

  @override
  String votingErrorWalletSyncTimeout(
    String duration,
    String scanned,
    String snapshot,
  ) {
    return 'Wallet sync did not reach this voting round snapshot within $duration. Scanned block $scanned of $snapshot. Let wallet sync catch up and retry.';
  }

  @override
  String get votingForumDiscussion => 'Forum discussion';

  @override
  String get votingGuardAccountLoadFailed => 'Couldn\'t load account';

  @override
  String get votingIneligibleTitle => 'Not eligible for this voting round';

  @override
  String get votingKeepSigning => 'Keep signing';

  @override
  String get votingKeepVoting => 'Keep voting';

  @override
  String get votingKeystoneAfterApproval =>
      'After approval, scan the signed QR displayed on Keystone.';

  @override
  String get votingKeystoneApproveTitle => 'Approve with Keystone';

  @override
  String votingKeystoneMemoLabel(int number, int total) {
    return 'Bundle $number of $total memo';
  }

  @override
  String get votingKeystoneNextBatch => 'The next signing batch is ready';

  @override
  String get votingKeystoneNextMemo => 'Next bundle memo';

  @override
  String get votingKeystoneOneApproval => 'One Keystone approval';

  @override
  String get votingKeystonePreviousMemo => 'Previous bundle memo';

  @override
  String votingKeystoneQrPartial(int count, int total) {
    return 'This QR signs $count of $total remaining bundles';
  }

  @override
  String get votingKeystoneScanInstruction =>
      'Scan QR on this screen with Keystone. Then, scan the signed voting QR displayed on Keystone with this device\'s camera';

  @override
  String get votingKeystoneScanSignature => 'Scan signature';

  @override
  String votingKeystoneSignLabel(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Sign $count voting bundles',
      one: 'Sign 1 voting bundle',
      zero: 'Preparing voting signatures',
    );
    return '$_temp0';
  }

  @override
  String get votingKeystoneUnexpectedUr =>
      'Open the signed voting QR on Keystone, then scan again.';

  @override
  String get votingLedgerApprovalNotice =>
      'Approving on Ledger authorizes this voting delegation. Review the memo below in Vizor before continuing; the device may not display this memo verbatim.';

  @override
  String get votingLedgerConfirmOpenBody =>
      'Approve the request to open the Zcash app on your Ledger.';

  @override
  String get votingLedgerFinishing => 'Finishing voting delegation';

  @override
  String get votingLedgerPanelTitle => 'Voting delegation';

  @override
  String get votingLedgerPleaseWait =>
      'Please wait while Vizor prepares your request.';

  @override
  String get votingLedgerPreparing => 'Preparing voting delegation';

  @override
  String get votingLedgerReconnect => 'Reconnect your Ledger and try again.';

  @override
  String get votingLedgerRequestRebuilt =>
      'Your vote request was rebuilt for compatibility with the live vote. Review it again on your Ledger.';

  @override
  String get votingLoadFailedRetry => 'Try again in a moment.';

  @override
  String votingMobileAccountLoadFailed(String error) {
    return 'Couldn\'t load account.\n$error';
  }

  @override
  String get votingMobileHeaderTitle => 'Voting';

  @override
  String get votingMobileKeystoneChecking => 'Checking voting signature...';

  @override
  String get votingMobileKeystoneDescription =>
      'Scan the voting request with Keystone, approve it, then scan the signed result with this device.';

  @override
  String get votingMobileKeystoneFailedTitle => 'Voting signature failed';

  @override
  String get votingMobileKeystoneNextBundle => 'Next voting bundle';

  @override
  String get votingMobileKeystonePreviousBundle => 'Previous voting bundle';

  @override
  String get votingMobileKeystoneReading => 'Reading voting signature...';

  @override
  String get votingMobileKeystoneScanCaption =>
      'Scan the signed voting QR shown on Keystone';

  @override
  String get votingMobileKeystoneSkipUnsigned => 'Skip unsigned bundles';

  @override
  String get votingMobileKeystoneTitle => 'Sign vote with Keystone';

  @override
  String get votingMobileLeaveWarning => 'Don’t leave this window.';

  @override
  String get votingMobileProgressSemantics =>
      'Active voting submission step progress';

  @override
  String get votingMobileProofNotice =>
      'Generating zero-knowledge proofs can take about 60 seconds, closing now may lose in-flight proof work.';

  @override
  String get votingMobileSubmitTitle => 'Submit vote';

  @override
  String get votingMobileSubmittedBody =>
      'Your vote has been submitted and can’t be changed.';

  @override
  String get votingMobileSubmittedTitle => 'Vote submitted';

  @override
  String get votingMobileSubmittingTitle => 'Submitting votes...';

  @override
  String get votingNavAllAnswered => 'All questions answered';

  @override
  String votingNavAnsweredProgress(int answered, int total) {
    return '$answered / $total answered';
  }

  @override
  String get votingNavReadyToReview => 'Your answers are ready to review.';

  @override
  String get votingNavTapToJump => 'Tap a question to jump to it.';

  @override
  String votingNavUnansweredCount(int count) {
    return 'Unanswered · $count';
  }

  @override
  String get votingNavUnansweredMenu => 'Unanswered questions';

  @override
  String get votingNoProposalsBody =>
      'This voting round does not contain any proposals.';

  @override
  String get votingNoProposalsTitle => 'No proposals';

  @override
  String get votingNotAvailable => 'Not available';

  @override
  String get votingNotEligible => 'Not eligible';

  @override
  String get votingOptionChoose => 'Choose';

  @override
  String get votingOptionSelected => 'Selected';

  @override
  String get votingPendingBody =>
      'You have an unfinished vote for this round. Resume to complete the submission.';

  @override
  String get votingPendingTitle => 'Vote in progress';

  @override
  String votingPirAhead(String expected, String reported) {
    return 'Configured PIR endpoints are ahead of this voting round snapshot. Expected snapshot block $expected; endpoints report $reported.';
  }

  @override
  String votingPirBehind(String expected, String reported) {
    return 'Voting PIR data is not ready for this voting round yet. Expected snapshot block $expected; PIR endpoints report $reported. Retry once the PIR service catches up.';
  }

  @override
  String votingPirNoMatch(String expected) {
    return 'No PIR endpoint matched this voting round snapshot. Expected snapshot block $expected.';
  }

  @override
  String votingPirNoMatchDiagnostics(String expected, String diagnostics) {
    return 'No PIR endpoint matched this voting round snapshot. Expected snapshot block $expected. Diagnostics: $diagnostics.';
  }

  @override
  String get votingPirUnreachable =>
      'Couldn\'t reach any configured PIR endpoint. Check your network connection and retry.';

  @override
  String get votingPollAlreadyUsed => 'Already used for this round';

  @override
  String votingPollClosed(String date) {
    return 'Closed $date';
  }

  @override
  String votingPollCloses(String date) {
    return 'Closes $date';
  }

  @override
  String get votingPollNotEligible => 'Not eligible for this round';

  @override
  String votingPollStarts(String date) {
    return 'Starts $date';
  }

  @override
  String get votingPollsEmptyBody =>
      'There are no token holder voting rounds to display yet.';

  @override
  String get votingPollsEmptyTitle => 'No voting rounds available';

  @override
  String get votingPollsLoadFailedTitle => 'Couldn\'t load voting rounds';

  @override
  String votingPowerMeta(String amount) {
    return 'Voting power $amount';
  }

  @override
  String get votingPowerUnavailableSentence => 'Voting power unavailable.';

  @override
  String get votingPowerUnavailableTitle => 'Voting power unavailable';

  @override
  String get votingPreparingPower => 'Preparing voting power.';

  @override
  String get votingPreparingPowerMeta => 'Preparing voting power';

  @override
  String votingPrivacyTrimNotice(String amount) {
    return '$amount is left out of this vote to keep your submission less identifiable.';
  }

  @override
  String votingProgressBundlesProved(int proved, int total) {
    return '$proved of $total bundles proved';
  }

  @override
  String votingProgressFinalizingDelegation(String suffix) {
    return 'Finalizing delegation$suffix';
  }

  @override
  String votingProgressReusingProof(String suffix) {
    return 'Reusing an in-progress proof$suffix';
  }

  @override
  String votingProgressWaitingConfirmation(String suffix) {
    return 'Waiting for submission and confirmation$suffix';
  }

  @override
  String get votingReceiptPower => 'Voting power';

  @override
  String votingRemainingBundles(int count, int total) {
    return '$count of $total remaining bundles';
  }

  @override
  String get votingRequestAccount => 'Choose an account';

  @override
  String get votingRequestBusy =>
      'Finish your current task to open the voting request.';

  @override
  String get votingRequestChanged =>
      'The voting round or account changed. Open the link again to review it.';

  @override
  String get votingRequestChecking => 'Checking link…';

  @override
  String get votingRequestConflict =>
      'You have a saved draft. Submitting this request will replace it.';

  @override
  String get votingRequestCurrent => 'Current';

  @override
  String get votingRequestEligibility => 'Checking voting eligibility…';

  @override
  String get votingRequestFailed =>
      'Couldn’t verify this voting request. Please try again.';

  @override
  String get votingRequestIneligible =>
      'This account can’t vote in this round.';

  @override
  String get votingRequestInvalid =>
      'This voting link is invalid or unsupported.';

  @override
  String get votingRequestNetwork =>
      'This voting link is for a different network.';

  @override
  String get votingRequestPaste => 'Paste voting link';

  @override
  String get votingRequestPending =>
      'This account has an unfinished vote. Open the poll to resume it.';

  @override
  String get votingRequestSoftware => 'Software wallet';

  @override
  String get votingRequestSync => 'Syncing wallet…';

  @override
  String get votingRequestTimeout => 'Your wallet is still syncing.';

  @override
  String get votingRequestTitle => 'Voting request';

  @override
  String get votingRequestVoted =>
      'This account has already voted in this round.';

  @override
  String get votingResultsFallbackTitle => 'Voting results';

  @override
  String get votingResultsHideDescription => 'Hide description';

  @override
  String votingResultsLoadFailed(String error) {
    return 'Couldn\'t load results: $error';
  }

  @override
  String get votingResultsNoProposals => 'No proposals in this round.';

  @override
  String get votingResultsPending => 'Results pending...';

  @override
  String votingResultsRoundLoadFailed(String error) {
    return 'Couldn\'t load voting round details: $error';
  }

  @override
  String get votingResultsShowDescription => 'Show description';

  @override
  String votingResultsTotalAmount(String amount) {
    return 'Total: $amount';
  }

  @override
  String votingResultsVotedFor(String choice) {
    return 'Voted: $choice';
  }

  @override
  String get votingResultsWinner => 'Winner';

  @override
  String get votingResultsYourVote => 'Your vote';

  @override
  String get votingReviewChooseOne =>
      'Choose at least one option before submitting.';

  @override
  String get votingReviewConfirmSubmit => 'Confirm & submit';

  @override
  String votingReviewLoadFailed(String error) {
    return 'Couldn\'t load review: $error';
  }

  @override
  String get votingReviewSkipped => 'Skipped';

  @override
  String get votingReviewTitle => 'Review your answers';

  @override
  String get votingScanHold =>
      'Hold the Keystone QR code steady in front of your camera';

  @override
  String get votingScanNoCamera =>
      'Keystone voting uses camera QR scanning only. Connect a camera and try again.';

  @override
  String get votingScanTitle => 'Scan voting signature';

  @override
  String get votingSignedOnlyBody =>
      'Vizor can submit now using only signatures already scanned from Keystone.';

  @override
  String get votingSignedOnlyTitle => 'Use signed bundles only?';

  @override
  String get votingSignedOnlyWarning =>
      'Unsigned bundles are skipped, which lowers voting power for this voting round.';

  @override
  String get votingSkip => 'Skip';

  @override
  String get votingSkipBundles => 'Skip bundles';

  @override
  String votingSkipDialogBody(int skipped, int total) {
    return 'You have not answered $skipped of $total questions. The review screen will mark them as skipped, and skipped questions will not be submitted.';
  }

  @override
  String get votingSkipDialogTitle => 'Skip unanswered questions?';

  @override
  String votingSnapshotBlock(String height) {
    return 'snapshot block $height';
  }

  @override
  String get votingSnapshotUnknown => 'the voting round snapshot block';

  @override
  String get votingSoftwareRequiredBody =>
      'Token holder voting requires a software account. Switch to a software account to vote in this round.';

  @override
  String get votingSoftwareRequiredTitle => 'Software account required';

  @override
  String get votingStatusActive => 'Active';

  @override
  String get votingStatusBodyKeepOpen =>
      'Don\'t close the window. Generating zero-knowledge proofs can take a while; closing now may lose in-flight proof work.';

  @override
  String get votingStatusBodyLedger =>
      'Keep Vizor open. Follow the instructions below for each voting bundle.';

  @override
  String get votingStatusClosed => 'Closed';

  @override
  String get votingStatusFailed => 'Voting failed.';

  @override
  String get votingStatusGenericError =>
      'Voting could not continue for this account. Retry, or switch to an eligible account if this account cannot vote in this voting round.';

  @override
  String get votingStatusTallying => 'Tallying';

  @override
  String get votingStatusTitleLedger => 'Voting with Ledger';

  @override
  String get votingStatusTitleSubmitting => 'Submitting votes';

  @override
  String get votingStatusVoted => 'Voted';

  @override
  String get votingStepCasting => 'Casting votes and submitting shares';

  @override
  String get votingStepFinalizing => 'Finalizing submission';

  @override
  String get votingStepProving => 'Proving voting authority';

  @override
  String get votingStepSigningKeystone => 'Signing with Keystone';

  @override
  String get votingStepSigningLedger => 'Signing with Ledger';

  @override
  String get votingStepSigningVault => 'Signing with Vizor Vault';

  @override
  String get votingSubmissionInProgress =>
      'Vote submission is still running. Wait for it to finish before removing an account or resetting the wallet.';

  @override
  String get votingSwitchAccount => 'Switch account';

  @override
  String get votingSwitchEligibleGuidance =>
      'Switch to an eligible account to vote.';

  @override
  String votingSyncBlocksRemaining(int count) {
    return '$count blocks remaining';
  }

  @override
  String votingSyncChainTip(int height) {
    return 'chain tip $height';
  }

  @override
  String votingSyncSynced(int height) {
    return 'Synced to block $height';
  }

  @override
  String get votingSyncWaitingBody =>
      'Your wallet is catching up to this voting round snapshot. Voting will continue automatically once the wallet has synced through the snapshot block.';

  @override
  String votingTerminalBundle(int number, String reason) {
    return 'bundle $number ($reason)';
  }

  @override
  String votingTerminalMultiple(String bundles) {
    return 'Delegation for $bundles cannot continue. Do not retry it; the transaction may already be on the chain.';
  }

  @override
  String get votingTerminalReasonDefault => 'it ended without confirming';

  @override
  String votingTerminalSingle(String bundle) {
    return 'Delegation $bundle cannot continue. Do not retry it; the transaction may already be on the chain.';
  }

  @override
  String get votingTokenHolderTitle => 'Token holder voting';

  @override
  String get votingUseSignedBundles => 'Skip and use signed bundles only';

  @override
  String get votingVaultClosed =>
      'Vizor Vault signing closed. Retry to continue from the saved signatures.';

  @override
  String get votingVaultConflict =>
      'This signature conflicts with saved voting data. Return to voting and check the round.';

  @override
  String get votingVaultInstructions =>
      'Check the voting round and voting power in Vizor Vault before signing.';

  @override
  String get votingVaultRoundName =>
      'Vizor Vault can’t display this voting round’s name. Choose another round.';

  @override
  String get votingVaultSaveFailed =>
      'Couldn’t save the voting signatures. Retry to check which bundles still need signing.';

  @override
  String get votingVaultSaved =>
      'You can submit with just the signatures already saved from Vizor Vault.';

  @override
  String get votingViewLess => 'View less';

  @override
  String get votingViewMore => 'View more';

  @override
  String get votingVoteLocked => 'Vote locked';

  @override
  String votingVotedOn(String date) {
    return 'Voted $date';
  }

  @override
  String walletLinkAccountsFound(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count accounts',
      one: '1 account',
    );
    return '$_temp0 found';
  }

  @override
  String walletLinkAccountsReadySubtitle(int ready, int imported) {
    String _temp0 = intl.Intl.pluralLogic(
      ready,
      locale: localeName,
      other: '$ready accounts',
      one: '1 account',
    );
    return '$_temp0 ready to import, $imported already imported.';
  }

  @override
  String walletLinkAlreadyImported(int count) {
    return '$count already imported';
  }

  @override
  String get walletLinkCameraRequired =>
      'Desktop link scanning needs a camera on this device.';

  @override
  String walletLinkContactsFound(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count contacts',
      one: '1 contact',
    );
    return '$_temp0 found';
  }

  @override
  String walletLinkContactsReadySubtitle(int found, int imported) {
    String _temp0 = intl.Intl.pluralLogic(
      found,
      locale: localeName,
      other: '$found contacts',
      one: '1 contact',
    );
    return '$_temp0 found, $imported already imported.';
  }

  @override
  String get walletLinkDeselectAll => 'Deselect all';

  @override
  String get walletLinkDesktopConfirmSubtitle => 'To link Vizor Mobile.';

  @override
  String get walletLinkDesktopEncryptedNotice =>
      'The code is encrypted with a one-time key and expires after a minute.';

  @override
  String get walletLinkDesktopEncryptedStrong =>
      'Only your phone can decode it.';

  @override
  String get walletLinkDesktopErrorDerivationMissing =>
      'Wallet account derivation metadata is not available.';

  @override
  String get walletLinkDesktopErrorExpiredBeforeShown =>
      'The mobile link expired before it could be shown.';

  @override
  String get walletLinkDesktopErrorFallback =>
      'Could not prepare the mobile link.';

  @override
  String get walletLinkDesktopErrorHardwareMetadataMissing =>
      'Hardware wallet metadata is not available.';

  @override
  String get walletLinkDesktopErrorLocked =>
      'Unlock this wallet before linking mobile.';

  @override
  String get walletLinkDesktopErrorNoAccounts =>
      'No wallet accounts are available to link.';

  @override
  String get walletLinkDesktopErrorPrepareFailed =>
      'Could not prepare the mobile link. Try again.';

  @override
  String get walletLinkDesktopErrorServerUnreachable =>
      'Could not reach the linking server. Try again.';

  @override
  String get walletLinkDesktopExpiredBody =>
      'For your security the link is only valid for a minute. Generate a fresh code and scan it again.';

  @override
  String walletLinkDesktopExpiresIn(String time) {
    return 'Expires in $time';
  }

  @override
  String get walletLinkDesktopGenerateNewCode => 'Generate new code';

  @override
  String get walletLinkDesktopInitialBody =>
      'Connect this wallet to your Vizor mobile app by scanning a one-time QR code.';

  @override
  String get walletLinkDesktopLinkedBody =>
      'Vizor Mobile was linked to this wallet.';

  @override
  String walletLinkDesktopLinkedCounts(int accountCount, int contactCount) {
    String _temp0 = intl.Intl.pluralLogic(
      accountCount,
      locale: localeName,
      other: '$accountCount accounts',
      one: '1 account',
    );
    String _temp1 = intl.Intl.pluralLogic(
      contactCount,
      locale: localeName,
      other: '$contactCount contacts',
      one: '1 contact',
    );
    return '$_temp0 and $_temp1 were imported on mobile.';
  }

  @override
  String get walletLinkDesktopLinkedTitle => 'Vizor Mobile linked successfully';

  @override
  String get walletLinkDesktopReadyToScan => '1/1 Ready to scan...';

  @override
  String get walletLinkDesktopRegenerate => 'Regenerate';

  @override
  String get walletLinkDesktopScanBody =>
      'Open Vizor on your phone → Add a wallet → Link Vizor Desktop';

  @override
  String get walletLinkDesktopScanTitle => 'Scan with Vizor mobile';

  @override
  String get walletLinkDesktopStartLinking => 'Start linking';

  @override
  String get walletLinkDesktopTitle => 'Link Vizor Mobile';

  @override
  String get walletLinkDesktopUnavailableTitle => 'Link unavailable';

  @override
  String get walletLinkErrorExpiredBody =>
      'The code on your computer timed out. On desktop, choose Generate new code and scan it again.';

  @override
  String get walletLinkErrorExpiredTitle => 'Link expired';

  @override
  String get walletLinkErrorFailedBody =>
      'Check that the desktop code is still visible, then scan it again.';

  @override
  String get walletLinkErrorFailedTitle => 'Couldn\'t open this link';

  @override
  String get walletLinkErrorInvalidBody =>
      'The code you scanned isn\'t a Vizor desktop link. On your computer, open Settings → Link Vizor Mobile.';

  @override
  String get walletLinkErrorInvalidTitle => 'Invalid QR code';

  @override
  String walletLinkImportContacts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Import $count contacts',
      one: 'Import 1 contact',
    );
    return '$_temp0';
  }

  @override
  String get walletLinkIntroNotice =>
      'This copies the wallet and contacts to the phone. Nothing on the computer changes, and you can use both.';

  @override
  String get walletLinkIntroReady => 'I\'m ready to scan';

  @override
  String get walletLinkIntroSubtitle =>
      'Copy your desktop wallet to this phone';

  @override
  String get walletLinkIntroTitle => 'Link with Desktop';

  @override
  String walletLinkLinkAccounts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Link $count accounts',
      one: 'Link 1 account',
    );
    return '$_temp0';
  }

  @override
  String get walletLinkNothingNewSubtitle =>
      'There is nothing new to import from this desktop link.';

  @override
  String get walletLinkNothingToImportBody =>
      'Everything in this desktop link is already on this phone.';

  @override
  String get walletLinkNothingToImportTitle => 'Nothing to import';

  @override
  String get walletLinkReadingLink => 'Reading link...';

  @override
  String get walletLinkScanCaption => 'Scan the Vizor desktop QR';

  @override
  String get walletLinkScanSubtitleDesktop => 'Scan the code on your desktop';

  @override
  String get walletLinkSelectAll => 'Select all';

  @override
  String get walletLinkStepOpenSettings => 'Go to Settings → Link Vizor Mobile';

  @override
  String get walletLinkStepScanQr =>
      'Scan the QR code on your desktop from the next screen.';

  @override
  String get walletLinkStepUnlockDesktop =>
      'Open & unlock your Vizor desktop app';

  @override
  String get walletMutationBusy =>
      'Finish the current wallet operation before starting another.';

  @override
  String get walletResetDeviceAuthFailed =>
      'Couldn\'t verify device ownership. Please try again.';

  @override
  String get walletResetDeviceAuthReason => 'Confirm reset Vizor';

  @override
  String get walletResetDeviceAuthRequired =>
      'Device authentication is required to reset Vizor.';

  @override
  String get walletResetFailed => 'Couldn\'t reset Vizor. Please try again.';

  @override
  String get walletResetGiftCardInFlight =>
      'A gift card is still being received. Wait for it to finish.';

  @override
  String get walletResetGiftCardWarning =>
      'A gift card is still being received. Resetting loses it.';

  @override
  String get windowsUpdateNotReady =>
      'This update is no longer ready to download. Check for updates again.';

  @override
  String get windowsUpdateTorRouteUnavailable =>
      'The software updater is not connected to Tor. Retry updates in Settings, or turn off Tor and try again.';

  @override
  String get zecReceiveVaultConnect => 'Connect Vizor Wallet';

  @override
  String get zecReceiveVaultKeys => 'Shielded + Quantum-Safe keys';

  @override
  String zecReceiveVaultScanMobile(String action) {
    return 'Tap $action, then scan the account QR in Vizor Vault.';
  }

  @override
  String get zecReceiveVaultShowQr => 'Show QR';

  @override
  String zecReceiveVaultShowQrMobile(
    String connect,
    String keys,
    String showQr,
  ) {
    return 'Tap $connect, select $keys, then tap $showQr.';
  }
}
