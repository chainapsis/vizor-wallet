import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

// The app's logger reaches release device logs; `dart:developer`'s does not.
import '../../main.dart' show log;
import '../app_bootstrap.dart';
import '../core/config/network_config.dart';
import '../core/config/swap_feature_config.dart';
import '../core/l10n/l10n.dart';
import '../core/storage/enhance_pir_preference_store.dart';
import '../core/storage/linux_keyring_coordinator.dart';
import '../core/storage/wallet_paths.dart';
import '../features/migration/services/ironwood_migration_background_credential_store.dart';
import '../features/send/services/quantum_safe_operation_lifecycle.dart';
import '../rust/api/sync.dart' as rust_sync;
import 'account_provider.dart';
import 'sync_provider.dart';

/// Whether the configured chain has a matching private enhancement service.
bool isEnhancePirAvailableForNetwork(String network) =>
    zcashNetworkFromName(network) == ZcashNetwork.mainnet;

/// Exposes private enhancement availability to both settings form factors.
final enhancePirAvailableProvider = Provider<bool>((ref) {
  final network = ref.watch(appBootstrapProvider).network;
  return isEnhancePirAvailableForNetwork(network);
});

/// Applies the effective setting to native background work. Overridable in tests.
final enhancePirBackgroundSinkProvider = Provider<Future<void> Function(bool)>(
  (_) => IronwoodMigrationBackgroundLifecycle.instance.setPrivateRecovery,
);

/// Overridable in tests; production writes go to shared preferences.
final enhancePirPreferenceStoreProvider = Provider<EnhancePirPreferenceStore>(
  (_) => const SharedPreferencesEnhancePirStore(),
);

/// Overridable in tests; production writes go to shared preferences.
final transparentOptOutStoreProvider = Provider<TransparentOptOutStore>(
  (_) => const SharedPreferencesTransparentOptOutStore(),
);

/// Reconciles the wallet's durable transparent policy with the private
/// queries setting. `true` raises it on mainnet, where private transparent
/// recovery runs; `false` lowers it to public on every network. Completes
/// with the current mode and generation, including a no-op, or with `null`
/// when no wallet exists. On failure the durable policy is unchanged.
typedef TransparentPolicyReconciler =
    Future<rust_sync.ApiAppliedTransparentPolicy?> Function(
      bool privateQueries,
    );

/// Reconciles the existing wallet database for `network`. It only reads the
/// stored database name, never mints one: with no wallet database named, as
/// during or after a reset, it reconciles nothing. Rust never creates a
/// missing wallet either.
TransparentPolicyReconciler walletTransparentPolicyReconciler(
  String network, {
  Future<String?> Function() resolveExistingDbPath = getExistingWalletDbPath,
}) => (privateQueries) async {
  final dbPath = await resolveExistingDbPath();
  if (dbPath == null) return null;
  return rust_sync.reconcileTransparentPolicy(
    dbPath: dbPath,
    network: network,
    privateQueries: privateQueries,
  );
};

/// Reads the wallet's durable transparent policy without changing it, or
/// `null` when no wallet exists.
typedef TransparentPolicyReader =
    Future<rust_sync.ApiAppliedTransparentPolicy?> Function();

/// Reads the existing wallet database for `network`, never minting a name or
/// creating a wallet.
TransparentPolicyReader walletTransparentPolicyReader(
  String network, {
  Future<String?> Function() resolveExistingDbPath = getExistingWalletDbPath,
}) => () async {
  final dbPath = await resolveExistingDbPath();
  if (dbPath == null) return null;
  return rust_sync.readTransparentPolicy(dbPath: dbPath, network: network);
};

/// Overridable in tests; production reconciles the wallet database.
final transparentPolicyReconcilerProvider =
    Provider<TransparentPolicyReconciler>(
      (ref) => walletTransparentPolicyReconciler(
        ref.watch(appBootstrapProvider).network,
      ),
    );

/// What startup did to the wallet's transparent policy; see
/// `applyEnhancePirPolicy`.
@immutable
class TransparentPolicyStartup {
  const TransparentPolicyStartup({
    this.appliedPolicy,
    this.optOutPending = false,
  });

  /// The policy startup resolved, or `null` when no wallet was reconciled.
  final rust_sync.ApiAppliedTransparentPolicy? appliedPolicy;

  /// Whether an explicit opt-out is still unfinished after startup's retry.
  final bool optOutPending;

  /// Recorded by the latest startup before any provider reads it.
  static TransparentPolicyStartup current = const TransparentPolicyStartup();
}

/// Overridable in tests; production reads [TransparentPolicyStartup.current].
final transparentPolicyStartupProvider = Provider<TransparentPolicyStartup>(
  (_) => TransparentPolicyStartup.current,
);

/// Whether an explicit opt-out still has to lower the wallet's transparent
/// policy: its marker is persisted, and startup retries it.
class TransparentOptOutPendingNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(transparentPolicyStartupProvider).optOutPending;

  void update(bool pending) => state = pending;
}

final transparentOptOutPendingProvider =
    NotifierProvider<TransparentOptOutPendingNotifier, bool>(
      TransparentOptOutPendingNotifier.new,
    );

/// The single toggle stays on while either query path is private, including
/// an unfinished turn-off. It also remains available to turn off a durable
/// private policy on a network without the private service.
final privateQueriesControlEnabledProvider = Provider<bool>(
  (ref) =>
      ref.watch(enhancePirProvider) ||
      ref.watch(transparentOptOutPendingProvider) ||
      ref.watch(walletTransparentPrivateProvider),
);

/// Whether the active account's latest transparent balance read was private,
/// published by [SyncNotifier]. Settings watches this rather than sync, so
/// showing Settings never starts a sync of its own.
class WalletTransparentPrivateNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void update(bool private) {
    if (state != private) state = private;
  }
}

final walletTransparentPrivateProvider =
    NotifierProvider<WalletTransparentPrivateNotifier, bool>(
      WalletTransparentPrivateNotifier.new,
    );

/// Whether turning private queries off would send
/// the wallet's transparent lookups to the server: its transparent policy is
/// still private, an opt-out is unfinished, or private queries are on for an
/// existing wallet, which then recovers its transparent funds privately.
final privateQueriesTurnOffDisclosesProvider = Provider<bool>((ref) {
  if (ref.watch(walletTransparentPrivateProvider) ||
      ref.watch(transparentOptOutPendingProvider)) {
    return true;
  }
  final hasAccounts =
      ref.watch(accountProvider).value?.accounts.isNotEmpty ?? false;
  return hasAccounts && ref.watch(enhancePirProvider);
});

/// Feedback while Private queries changes, or after it could not.
enum EnhancePirTransition {
  /// The setting is changing.
  changing,

  /// The setting could not change at all.
  unchanged,

  /// Private queries are on but the wallet's transparent policy could not be
  /// raised yet. The startup and sync raise paths retry it.
  raisePending,

  /// Turning off failed. Both query paths remain private and the same toggle
  /// can retry the turn-off.
  optOutPending,

  /// A NEAR swap privacy choice for an unreadable setting applies but couldn't
  /// be saved.
  unsavedForSession;

  String message(AppLocalizations l10n) => switch (this) {
    EnhancePirTransition.changing => l10n.enhancePirChanging,
    EnhancePirTransition.unchanged => l10n.enhancePirUnchanged,
    EnhancePirTransition.raisePending => l10n.enhancePirRaisePending,
    EnhancePirTransition.optOutPending => l10n.enhancePirOptOutPending,
    EnhancePirTransition.unsavedForSession => l10n.nearSwapPrivacyUnsaved,
  };
}

/// Private queries are an **install-scoped** preference: they are chosen
/// once and apply to every wallet that lives on this device, including a
/// wallet created after a full reset. It is stored outside the secure-store
/// bucket that `AppSecureStore.deleteAll()` wipes, and the reset path
/// deliberately leaves it alone — see [kEnhancePirEnabledPreferenceKey].
///
/// The toggle is serialized with wallet resets and account mutations on every
/// platform through [LinuxKeyringCoordinator.runMutation].
class EnhancePirNotifier extends Notifier<bool> {
  @override
  bool build() {
    final bootstrap = ref.watch(appBootstrapProvider);
    // An unreadable setting is private for this launch.
    return ref.watch(transparentPolicyStartupProvider).optOutPending ||
        (ref.watch(enhancePirAvailableProvider) &&
            (bootstrap.enhancePirEnabled ?? true));
  }

  Future<void> set(bool enabled) async {
    final effectiveEnabled = enabled && ref.read(enhancePirAvailableProvider);
    if (effectiveEnabled == state && (effectiveEnabled || !_controlEnabled)) {
      return;
    }
    await _transition(() => effectiveEnabled ? _enable() : _disable());
  }

  Future<void> _transition(
    Future<EnhancePirTransition?> Function() change,
  ) async {
    final transition = ref.read(enhancePirTransitionProvider.notifier);
    if (ref.read(enhancePirTransitionProvider) ==
        EnhancePirTransition.changing) {
      return;
    }
    transition.update(EnhancePirTransition.changing);
    try {
      EnhancePirTransition? outcome;
      await ref
          .read(linuxKeyringCoordinatorProvider)
          .runMutation(
            () => ref.read(syncProvider.notifier).withRecoverySettingPaused(
              () async {
                outcome = await change();
              },
            ),
          );
      transition.update(outcome);
    } catch (error) {
      log('Private queries setting unchanged: $error');
      transition.update(EnhancePirTransition.unchanged);
    }
  }

  // Apply the stricter state first. A failed save of the setting changes
  // nothing that weakens privacy. Once the setting is saved it stays: a
  // transparent reconcile that fails afterwards leaves the shielded setting
  // where the user put it and is retried, never rolled back.

  /// Returns the feedback to show, or `null` when everything applied.
  Future<EnhancePirTransition?> _enable() async {
    final store = ref.read(enhancePirPreferenceStoreProvider);
    final reconcile = ref.read(transparentPolicyReconcilerProvider);
    await ref.read(enhancePirBackgroundSinkProvider)(true);
    try {
      await store.writeEnabled(true);
    } catch (_) {
      // The native value changed before the save. Restore it too when the
      // saved choice and foreground runtime remain unchanged.
      try {
        await ref.read(enhancePirBackgroundSinkProvider)(state);
      } catch (error) {
        log('Could not restore private background recovery: $error');
      }
      rethrow;
    }
    rust_sync.setEnhancePirEnabled(enabled: true);
    rust_sync.setEnhancePirPreferenceConfirmed(confirmed: true);
    state = true;
    // Turning private queries on supersedes an unfinished opt-out. Startup
    // ignores a stale marker while the setting is on, so a failed clear only
    // leaves it to be cleared later.
    await _clearOptOutMarker();
    try {
      ref
          .read(syncProvider.notifier)
          .adoptAppliedTransparentPolicy(await reconcile(true));
    } catch (error) {
      // Shielded private queries stay on. The startup and sync raise paths
      // retry the transparent raise; nothing public was enabled.
      log('Could not raise the transparent policy yet: $error');
      return EnhancePirTransition.raisePending;
    }
    return null;
  }

  /// Returns the feedback to show, or `null` when everything applied.
  Future<EnhancePirTransition?> _disable() async {
    final store = ref.read(enhancePirPreferenceStoreProvider);
    final optOut = ref.read(transparentOptOutStoreProvider);
    final reconcile = ref.read(transparentPolicyReconcilerProvider);
    // Persist the unfinished opt-out before anything weakens, so startup
    // finishes it if the app dies meanwhile. If saving fails, nothing changes.
    await optOut.writePending(true);
    ref.read(transparentOptOutPendingProvider.notifier).update(true);
    try {
      await store.writeEnabled(false);
    } catch (_) {
      // The setting is still on, so startup ignores the marker; clear it
      // anyway so the toggle does not report an opt-out that never started.
      await _clearOptOutMarker();
      rethrow;
    }
    final discovery = ref.read(quantumSafeOperationLifecycleProvider);
    try {
      // Lowering deletes the files a private discovery holds open, which
      // Windows refuses. Rust waits for that discovery to let go of them;
      // other accepted work, such as a broadcast, needs no wait.
      discovery.stopDiscovery();
      // Adopted at once, before any further wait, so the visible state and
      // the account-switch cache demote as soon as the policy changed.
      ref
          .read(syncProvider.notifier)
          .adoptAppliedTransparentPolicy(await reconcile(false));
      // Before discovery may run again, or it would find the setting still on
      // and raise the policy.
      rust_sync.setEnhancePirEnabled(enabled: false);
    } catch (error) {
      // Keep both runtime query paths private until lowering succeeds. The
      // saved intent survives a crash; the same toggle retries it now.
      log('Could not lower the transparent policy yet: $error');
      final available = ref.read(enhancePirAvailableProvider);
      rust_sync.setEnhancePirEnabled(enabled: available);
      state = true;
      try {
        await ref.read(enhancePirBackgroundSinkProvider)(available);
      } catch (error) {
        log('Could not retain private background recovery: $error');
      }
      return EnhancePirTransition.optOutPending;
    } finally {
      discovery.allowDiscovery();
    }
    state = false;
    try {
      await ref.read(enhancePirBackgroundSinkProvider)(false);
    } catch (error) {
      // Background tracking stays foreground-only until the next launch
      // reapplies the setting; nothing public is issued meanwhile.
      log('Could not release private background recovery: $error');
    }
    await _clearOptOutMarker();
    return null;
  }

  /// Clears the pending UI state once the policy has changed. A failed
  /// persisted clear leaves a harmless retry at startup: lowering an already
  /// public wallet changes nothing.
  Future<void> _clearOptOutMarker() async {
    try {
      await ref.read(transparentOptOutStoreProvider).writePending(false);
    } catch (error) {
      log('Could not clear the private queries opt-out marker: $error');
    }
    ref.read(transparentOptOutPendingProvider.notifier).update(false);
  }

  /// Reapplies the install's saved choice after a full wallet reset succeeds.
  /// Call while the reset still owns the wallet mutation and native work is
  /// paused. The old wallet's pending opt-out is cleared without reconciling
  /// any database, so it cannot govern the next wallet. Storage or native
  /// failures throw; the reset must remain retryable until this completes.
  Future<void> restoreAfterWalletReset() async {
    final saved = await ref
        .read(enhancePirPreferenceStoreProvider)
        .readEnabled();
    final enabled = (saved ?? true) && ref.read(enhancePirAvailableProvider);
    await ref.read(transparentOptOutStoreProvider).writePending(false);
    await ref.read(enhancePirBackgroundSinkProvider)(enabled);
    rust_sync.setEnhancePirEnabled(enabled: enabled);
    rust_sync.setEnhancePirPreferenceConfirmed(confirmed: saved != null);
    state = enabled;
    TransparentPolicyStartup.current = const TransparentPolicyStartup();
    ref.read(transparentOptOutPendingProvider.notifier).update(false);
    ref.read(walletTransparentPrivateProvider.notifier).update(false);
    ref.read(enhancePirTransitionProvider.notifier).update(null);
    ref.read(nearSwapPrivacyTransitionProvider.notifier).update(null);
  }

  bool get _controlEnabled =>
      state ||
      ref.read(transparentOptOutPendingProvider) ||
      ref.read(walletTransparentPrivateProvider);

  Future<void> toggle() => set(!_controlEnabled);
}

final enhancePirProvider = NotifierProvider<EnhancePirNotifier, bool>(
  EnhancePirNotifier.new,
);

class EnhancePirTransitionNotifier extends Notifier<EnhancePirTransition?> {
  @override
  EnhancePirTransition? build() => null;
  void update(EnhancePirTransition? transition) => state = transition;
}

final enhancePirTransitionProvider =
    NotifierProvider<EnhancePirTransitionNotifier, EnhancePirTransition?>(
      EnhancePirTransitionNotifier.new,
    );

/// Feedback for the NEAR swap privacy toggle, shown under its own row.
final nearSwapPrivacyTransitionProvider =
    NotifierProvider<EnhancePirTransitionNotifier, EnhancePirTransition?>(
      EnhancePirTransitionNotifier.new,
    );

final nearSwapPrivacyPreferenceStoreProvider =
    Provider<EnhancePirPreferenceStore>(
      (_) => const SharedPreferencesEnhancePirStore(
        key: kNearSwapPrivacyPreferenceKey,
      ),
    );

/// Install-scoped opt-in for one-time addresses on new swaps. Private queries
/// don't affect it, and payments to addresses already handed out are found
/// whatever it says. It is `null` while the saved choice couldn't be read,
/// which blocks quotes that would choose between a one-time and an ordinary
/// address until the user chooses again, so an unreadable opt-in never turns
/// into a quiet opt-out.
class NearSwapPrivacyNotifier extends Notifier<bool?> {
  @override
  bool? build() => ref.watch(enhancePirAvailableProvider)
      ? ref.watch(appBootstrapProvider).nearSwapPrivacyEnabled
      : false;

  /// Saves `enabled`, then applies it to Rust, which reads it when reserving a
  /// new address and when a swap recovery round or filter step picks the
  /// accounts it watches. Turning it on requests a round, so every eligible
  /// account is watched now. A failed save changes nothing, except that an
  /// unreadable setting takes the choice for this session anyway.
  Future<void> set(bool enabled) async {
    final feedback = ref.read(nearSwapPrivacyTransitionProvider.notifier);
    if (enabled == state ||
        (enabled && !ref.read(enhancePirAvailableProvider)) ||
        ref.read(nearSwapPrivacyTransitionProvider) ==
            EnhancePirTransition.changing) {
      return;
    }
    feedback.update(EnhancePirTransition.changing);
    EnhancePirTransition? unsaved;
    try {
      await ref
          .read(nearSwapPrivacyPreferenceStoreProvider)
          .writeEnabled(enabled);
    } catch (error) {
      log('NEAR swap privacy not saved: $error');
      if (!ref.mounted) return;
      if (state != null) {
        return feedback.update(EnhancePirTransition.unchanged);
      }
      unsaved = EnhancePirTransition.unsavedForSession;
    }
    rust_sync.setNearSwapPrivacyEnabled(enabled: enabled);
    if (!ref.mounted) return;
    state = enabled;
    feedback.update(unsaved);
    if (enabled) ref.read(syncProvider.notifier).requestSwapRecovery();
  }

  /// Flips the setting. An unreadable one counts as off, so this turns it on.
  Future<void> toggle() => set(!(state ?? false));
}

final nearSwapPrivacyProvider =
    NotifierProvider<NearSwapPrivacyNotifier, bool?>(
      NearSwapPrivacyNotifier.new,
    );

/// Whether Settings offers NEAR swap privacy: swaps are enabled here and the
/// private service exists for this network.
final nearSwapPrivacySettingAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(swapFeatureEnabledProvider) &&
      ref.watch(enhancePirAvailableProvider),
);

/// Whether swap recovery uses the private query server, so Settings offers
/// its picker even with Private queries off: NEAR swap privacy is on, or the
/// wallet still watches an account (see `SwapRecoveryStatus.watching`), read
/// again after every swap recovery round. Without accounts, as on Welcome,
/// nothing is watched.
final swapRecoveryUsesServerProvider = FutureProvider<bool>((ref) async {
  if (ref.watch(nearSwapPrivacyProvider) == true) return true;
  if (ref.watch(accountProvider).value?.accounts.isEmpty ?? true) return false;
  ref.watch(swapRecoveryRoundsProvider);
  final status = await ref.read(swapRecoveryStatusReaderProvider)();
  return status?.watching ?? false;
});
