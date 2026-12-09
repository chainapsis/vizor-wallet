import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/clipboard/sensitive_clipboard.dart';
import '../../../core/config/app_version_config.dart';
import '../../../core/config/support_contact.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/mobile/mobile_action_card.dart';
import '../../../core/widgets/mobile/mobile_section.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../activity/activity_row_mapper.dart' show formatActivityTimestamp;
import '../../address_book/models/address_book_contact.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../address_book/widgets/mobile_recipient_list.dart';
import '../../send/widgets/send_recipient_resolver.dart';
import 'security_diagnostics_report.dart';
import 'support_diagnostics_source.dart';

/// Route of the hidden support page.
const kMobileSecurityDiagnosticsPath = '/settings/security-diagnostics';

/// Hidden support page. The user picks what they need help with, agrees to
/// that topic's contents, then copies a report and sends it to support
/// themselves. Reports hold raw values; the page states no verdict.
class MobileSecurityDiagnosticsScreen extends ConsumerStatefulWidget {
  const MobileSecurityDiagnosticsScreen({
    super.key,
    this.source = const SupportDiagnosticsSource(),
    this.copyText = _copyReport,
    this.now = DateTime.now,
  });

  final SupportDiagnosticsSource source;
  final Future<void> Function(String text) copyText;
  final DateTime Function() now;

  static Future<void> _copyReport(String text) =>
      // No auto-clear: the customer pastes it into a support message.
      SensitiveClipboard.copyText(text, autoClear: false);

  @override
  ConsumerState<MobileSecurityDiagnosticsScreen> createState() =>
      _MobileSecurityDiagnosticsScreenState();
}

class _MobileSecurityDiagnosticsScreenState
    extends ConsumerState<MobileSecurityDiagnosticsScreen> {
  SupportDiagnosticsTopic? _topic;
  bool _agreed = false;
  _Loaded? _loaded;
  bool _failed = false;
  bool _loadingMore = false;
  int _generation = 0;

  SupportDiagnosticsSource get _source => widget.source;

  void _choose(SupportDiagnosticsTopic topic) {
    unawaited(AppHaptics.action());
    setState(() {
      _topic = topic;
      _agreed = false;
    });
  }

  /// Back from a topic returns to the topic list, not out of the page.
  void _leaveTopic() {
    _generation++;
    setState(() {
      _topic = null;
      _agreed = false;
      _loaded = null;
      _failed = false;
      _loadingMore = false;
    });
  }

  void _agree() {
    unawaited(AppHaptics.action());
    setState(() => _agreed = true);
    unawaited(_load());
  }

  Future<void> _load() async {
    final topic = _topic;
    if (topic == null) return;
    final generation = ++_generation;
    setState(() {
      _loaded = null;
      _failed = false;
    });
    try {
      final loaded = await _read(topic);
      if (!mounted || generation != _generation) return;
      setState(() => _loaded = loaded);
    } catch (e) {
      log('MobileSecurityDiagnosticsScreen._load: $e');
      if (!mounted || generation != _generation) return;
      setState(() => _failed = true);
    }
  }

  Future<_Loaded> _read(SupportDiagnosticsTopic topic) async {
    final common = SupportDiagnosticsCommon(
      app: _appInfo,
      install: await _source.install(),
      network: _source.network(ref),
      generatedAt: widget.now(),
    );
    switch (topic) {
      case SupportDiagnosticsTopic.unrecognizedSend:
        final wallet = await _source.sends(ref);
        return _Loaded(
          common: common,
          wallet: wallet,
          sends: wallet.sends,
          hasMore: wallet.hasMore,
        );
      case SupportDiagnosticsTopic.balanceSync:
        rust_sync.WalletBalance? balance;
        SupportDiagnosticsMigration? migration;
        try {
          balance = await _source.balance(ref);
        } catch (e) {
          log('MobileSecurityDiagnosticsScreen balance: $e');
        }
        try {
          migration = await _source.migration(ref);
        } catch (e) {
          log('MobileSecurityDiagnosticsScreen migration: $e');
        }
        return _Loaded(
          common: common,
          report: buildBalanceSyncReport(
            common: common,
            sync: _source.sync(ref),
            account: _source.account(ref),
            balance: balance,
            migration: migration,
          ),
        );
      case SupportDiagnosticsTopic.stuckSend:
        return _Loaded(
          common: common,
          report: buildStuckSendReport(
            common: common,
            sync: _source.sync(ref),
            unmined: await _source.unminedSends(ref),
          ),
        );
      case SupportDiagnosticsTopic.device:
        return _Loaded(common: common, report: buildDeviceReport(common));
    }
  }

  Future<void> _loadMore() async {
    final loaded = _loaded;
    final sends = loaded?.sends;
    if (loaded == null || sends == null || sends.isEmpty || _loadingMore) {
      return;
    }
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final page = await _source.sends(ref, beforeTxidHex: sends.last.txidHex);
      if (!mounted || generation != _generation) return;
      setState(() {
        _loaded = loaded.withPage(page);
        _loadingMore = false;
      });
    } catch (e) {
      log('MobileSecurityDiagnosticsScreen._loadMore: $e');
      if (!mounted || generation != _generation) return;
      setState(() => _loadingMore = false);
      showAppToast(
        context,
        context.l10n.securityDiagnosticsLoadFailed,
        tone: AppToastTone.destructive,
      );
    }
  }

  SecurityDiagnosticsAppInfo get _appInfo => SecurityDiagnosticsAppInfo(
    version: kVizorReleaseVersion,
    buildNumber: kVizorReleaseBuildNumber,
    flavor: kVizorReleaseFlavor,
    platform: defaultTargetPlatform.name,
    osVersion: _osVersion(),
  );

  static String _osVersion() {
    try {
      return Platform.operatingSystemVersion;
    } catch (_) {
      return 'unknown';
    }
  }

  Future<void> _copy(
    String text, {
    required String copied,
    required String failed,
  }) async {
    try {
      await widget.copyText(text);
    } catch (e) {
      log('MobileSecurityDiagnosticsScreen._copy: $e');
      if (!mounted) return;
      showAppToast(context, failed, tone: AppToastTone.destructive);
      return;
    }
    unawaited(AppHaptics.copy());
    if (!mounted) return;
    showAppToast(context, copied);
  }

  /// Copies what the screen shows: privacy mode leaves amounts out.
  void _copyReport(String report) {
    final l10n = context.l10n;
    unawaited(
      _copy(
        ref.read(privacyModeProvider)
            ? maskSupportReportAmounts(report)
            : report,
        copied: l10n.securityDiagnosticsReportCopied,
        failed: l10n.securityDiagnosticsCopyFailed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final topic = _topic;
    return PopScope(
      canPop: topic == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leaveTopic();
      },
      child: Scaffold(
        backgroundColor: colors.background.window,
        body: Column(
          children: [
            SafeArea(
              bottom: false,
              child: MobileTopNav.back(
                title: context.l10n.securityDiagnosticsTitle,
                onBack: topic == null ? () => context.pop() : _leaveTopic,
              ),
            ),
            Expanded(
              child: topic == null
                  ? _picker(context)
                  : !_agreed
                  ? _consent(context, topic)
                  : _diagnostics(context, topic),
            ),
          ],
        ),
      ),
    );
  }

  Widget _picker(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final topics = [
      (
        SupportDiagnosticsTopic.unrecognizedSend,
        AppIcons.arrowUpward,
        l10n.securityDiagnosticsTopicSend,
        l10n.securityDiagnosticsTopicSendDetail,
      ),
      (
        SupportDiagnosticsTopic.balanceSync,
        AppIcons.sync,
        l10n.securityDiagnosticsTopicBalance,
        l10n.securityDiagnosticsTopicBalanceDetail,
      ),
      (
        SupportDiagnosticsTopic.stuckSend,
        AppIcons.time,
        l10n.securityDiagnosticsTopicStuck,
        l10n.securityDiagnosticsTopicStuckDetail,
      ),
      (
        SupportDiagnosticsTopic.device,
        AppIcons.help,
        l10n.securityDiagnosticsTopicDevice,
        l10n.securityDiagnosticsTopicDeviceDetail,
      ),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        kMobilePageMargin,
        AppSpacing.xs,
        kMobilePageMargin,
        AppSpacing.lg,
      ),
      children: [
        Text(
          l10n.securityDiagnosticsPickerBody,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        for (final (topic, icon, title, detail) in topics) ...[
          MobileActionCard(
            key: ValueKey('security_diagnostics_topic_${topic.reportName}'),
            icon: icon,
            title: title,
            subtitle: detail,
            onTap: () => _choose(topic),
          ),
          const SizedBox(height: AppSpacing.s),
        ],
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.securityDiagnosticsSwapHint,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
      ],
    );
  }

  Widget _consent(BuildContext context, SupportDiagnosticsTopic topic) {
    final l10n = context.l10n;
    final colors = context.colors;
    final (title, included, excluded) = switch (topic) {
      SupportDiagnosticsTopic.unrecognizedSend => (
        l10n.securityDiagnosticsTopicSend,
        [
          l10n.securityDiagnosticsIncludesSend,
          l10n.securityDiagnosticsIncludesFirstSend,
        ],
        l10n.securityDiagnosticsExcludesSend,
      ),
      SupportDiagnosticsTopic.balanceSync => (
        l10n.securityDiagnosticsTopicBalance,
        [
          l10n.securityDiagnosticsIncludesBalance,
          l10n.securityDiagnosticsIncludesSync,
          l10n.securityDiagnosticsIncludesAccount,
        ],
        l10n.securityDiagnosticsExcludesBalance,
      ),
      SupportDiagnosticsTopic.stuckSend => (
        l10n.securityDiagnosticsTopicStuck,
        [
          l10n.securityDiagnosticsIncludesUnmined,
          l10n.securityDiagnosticsIncludesSync,
        ],
        l10n.securityDiagnosticsExcludesStuck,
      ),
      SupportDiagnosticsTopic.device => (
        l10n.securityDiagnosticsTopicDevice,
        const <String>[],
        l10n.securityDiagnosticsExcludesDevice,
      ),
    };
    // The button sits below the list rather than over it, so nothing the
    // user is agreeing to hides behind it.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.xs,
              kMobilePageMargin,
              AppSpacing.md,
            ),
            children: [
              Text(
                title,
                style: AppTypography.bodyLarge.copyWith(
                  color: colors.text.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              MobileSection(
                title: l10n.securityDiagnosticsIncludesTitle,
                child: MobileSectionRows(
                  rows: [
                    // Topic-specific items lead; the shared ones follow.
                    for (final text in [
                      ...included,
                      l10n.securityDiagnosticsIncludesApp,
                      l10n.securityDiagnosticsIncludesNetwork,
                    ])
                      _ConsentItem(included: true, text: text),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              MobileSection(
                title: l10n.securityDiagnosticsExcludesTitle,
                child: _ConsentItem(included: false, text: excluded),
              ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.s,
              kMobilePageMargin,
              kMobileFooterGap,
            ),
            child: AppButton(
              key: const ValueKey('security_diagnostics_agree'),
              expand: true,
              onPressed: _agree,
              child: Text(l10n.securityDiagnosticsAgree),
            ),
          ),
        ),
      ],
    );
  }

  Widget _diagnostics(BuildContext context, SupportDiagnosticsTopic topic) {
    if (_failed) return _LoadFailed(onRetry: () => unawaited(_load()));
    final loaded = _loaded;
    if (loaded == null) return const SizedBox.shrink();
    final report = loaded.report;
    if (report != null) return _reportContent(context, report);
    return _sendsContent(context, loaded);
  }

  /// Topics with one report: what will be copied is shown before it is.
  Widget _reportContent(BuildContext context, String report) {
    final l10n = context.l10n;
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.xs,
              kMobilePageMargin,
              AppSpacing.md,
            ),
            children: [
              MobileSection(
                title: l10n.securityDiagnosticsReportSection,
                padding: const EdgeInsets.all(AppSpacing.sm),
                child: Text(
                  // Amounts follow privacy mode on screen; Copy sends them.
                  ref.watch(privacyModeProvider)
                      ? maskSupportReportAmounts(report)
                      : report,
                  key: const ValueKey('security_diagnostics_report_preview'),
                  style: AppTypography.codeMedium.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SupportEmail(onCopy: _copyEmail),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.s,
              kMobilePageMargin,
              kMobileFooterGap,
            ),
            child: AppButton(
              key: const ValueKey('security_diagnostics_copy_report'),
              expand: true,
              onPressed: () => _copyReport(report),
              child: Text(l10n.securityDiagnosticsCopyReport),
            ),
          ),
        ),
      ],
    );
  }

  void _copyEmail() {
    final l10n = context.l10n;
    unawaited(
      _copy(
        kVizorSupportEmail,
        copied: l10n.securityDiagnosticsEmailCopied,
        failed: l10n.securityDiagnosticsEmailCopyFailed,
      ),
    );
  }

  Widget _sendsContent(BuildContext context, _Loaded loaded) {
    final l10n = context.l10n;
    final colors = context.colors;
    final contacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final hideAmounts = ref.watch(privacyModeProvider);
    final sends = loaded.sends ?? const <rust_sync.SecurityDiagnosticSend>[];
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        kMobilePageMargin,
        AppSpacing.xs,
        kMobilePageMargin,
        AppSpacing.lg,
      ),
      children: [
        MobileSection(
          title: l10n.securityDiagnosticsSendsSection,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: sends.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Text(
                    l10n.securityDiagnosticsNoSends,
                    style: AppTypography.bodyMedium.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                )
              : MobileSectionRows(
                  rows: [
                    for (final send in sends)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.s,
                        ),
                        child: _sendRow(
                          context,
                          send,
                          contacts,
                          hideAmounts,
                          loaded,
                        ),
                      ),
                  ],
                ),
        ),
        if (loaded.hasMore) ...[
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('security_diagnostics_show_more'),
            variant: AppButtonVariant.secondary,
            expand: true,
            onPressed: _loadingMore ? null : () => unawaited(_loadMore()),
            child: Text(l10n.securityDiagnosticsShowMore),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        _SupportEmail(onCopy: _copyEmail),
      ],
    );
  }

  /// A send as Send and Pay list their recipients: who on the left, the
  /// amount and time on the right. Tapping copies its report.
  Widget _sendRow(
    BuildContext context,
    rust_sync.SecurityDiagnosticSend send,
    Iterable<AddressBookContact> contacts,
    bool hideAmounts,
    _Loaded loaded,
  ) {
    final l10n = context.l10n;
    final recipient = send.recipients
        .where((r) => r.address != null)
        .firstOrNull;
    final address = recipient?.address;
    final contact = address == null
        ? null
        : sendRecipientContactFor(contacts: contacts, address: address);
    final seconds = send.blockTime;
    final time = seconds == null || seconds <= 0
        ? l10n.commonPending
        : formatActivityTimestamp(
            l10n,
            DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
          );
    final amount = hideAmounts
        ? fixedPrivacyMask()
        : '${formatZecAmount(_sentZatoshi(send))} ZEC'; // l10n-ignore: currency ticker
    return MobileRecipientRow(
      key: ValueKey('security_diagnostics_send_${send.txidHex}'),
      name: address == null
          ? l10n.securityDiagnosticsRecipientNotRecorded
          : contact?.label,
      profilePictureId: contact?.profilePictureId,
      address: address ?? '',
      longAddress: false,
      isShielded: contact == null && recipient != null
          ? recipient.outputPool != 0
          : null,
      amountText: amount,
      timeLabel: time,
      onTap: () => _copyReport(
        buildUnrecognizedSendReport(
          common: loaded.common,
          wallet: loaded.wallet!,
          send: send,
          contacts: contacts,
        ),
      ),
    );
  }

  /// Outputs that left the wallet, or the net debit when none were recorded.
  static BigInt _sentZatoshi(rust_sync.SecurityDiagnosticSend send) {
    final external = send.recipients.fold<BigInt>(
      BigInt.zero,
      (sum, r) => sum + r.valueZatoshi,
    );
    if (external > BigInt.zero) return external;
    final delta = send.accountBalanceDelta;
    return delta == null || delta >= 0 ? BigInt.zero : BigInt.from(-delta);
  }
}

/// Where the copied report goes: the support address, copied on tap, as the
/// swap help card offers it.
class _SupportEmail extends StatelessWidget {
  const _SupportEmail({required this.onCopy});

  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return MobileSection(
      title: l10n.securityDiagnosticsSupportSection,
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.securityDiagnosticsSupportBody,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('security_diagnostics_copy_email'),
            variant: AppButtonVariant.secondary,
            expand: true,
            trailing: const AppIcon(AppIcons.copy),
            onPressed: onCopy,
            child: const Text(kVizorSupportEmail),
          ),
        ],
      ),
    );
  }
}

/// One line of the consent lists: a check for what the report holds, a
/// cross for what it never holds, so the two lists differ by more than color.
class _ConsentItem extends StatelessWidget {
  const _ConsentItem({required this.included, required this.text});

  final bool included;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: AppIcon(
              included ? AppIcons.check : AppIcons.cross,
              size: AppIconSize.medium,
              color: included ? colors.icon.accent : colors.icon.muted,
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Text(
              text,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Loaded {
  const _Loaded({
    required this.common,
    this.report,
    this.wallet,
    this.sends,
    this.hasMore = false,
  });

  final SupportDiagnosticsCommon common;

  /// The whole report, for topics that copy one report.
  final String? report;

  /// The first page of sends; its wallet-wide markers go into every report.
  final rust_sync.SecurityDiagnostics? wallet;
  final List<rust_sync.SecurityDiagnosticSend>? sends;
  final bool hasMore;

  _Loaded withPage(rust_sync.SecurityDiagnostics page) => _Loaded(
    common: common,
    wallet: wallet,
    sends: [...?sends, ...page.sends],
    hasMore: page.hasMore,
  );
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(kMobilePageMargin),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            l10n.securityDiagnosticsLoadFailed,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            variant: AppButtonVariant.secondary,
            onPressed: onRetry,
            child: Text(l10n.commonRetry),
          ),
        ],
      ),
    );
  }
}
