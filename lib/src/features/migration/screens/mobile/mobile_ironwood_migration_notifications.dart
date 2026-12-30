part of 'mobile_ironwood_migration_flow_screen.dart';

class _MobileMigrationNotificationPermissionScreen
    extends ConsumerStatefulWidget {
  const _MobileMigrationNotificationPermissionScreen({this.privatePlan});

  final rust_sync.OrchardMigrationPrivatePlan? privatePlan;

  @override
  ConsumerState<_MobileMigrationNotificationPermissionScreen> createState() =>
      _MobileMigrationNotificationPermissionScreenState();
}

class _MobileMigrationNotificationPermissionScreenState
    extends ConsumerState<_MobileMigrationNotificationPermissionScreen> {
  AppLifecycleListener? _lifecycleListener;
  var _busy = false;
  var _continueFailed = false;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(onResume: _refreshAfterSettings);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refreshAfterSettings());
    });
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  Future<void> _refreshAfterSettings() async {
    if (_busy) return;
    try {
      final status = await ref
          .read(ironwoodMigrationServiceProvider)
          .notificationAuthorizationStatus();
      if (!mounted) return;
      if (status.allowsBackgroundMigration) {
        await _continueAfterNotificationGate();
      }
    } catch (_) {
      // Native status is fail-closed; keep the explanatory screen visible.
    }
  }

  Future<void> _allowNotifications() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _continueFailed = false;
    });
    try {
      final service = ref.read(ironwoodMigrationServiceProvider);
      final current = await service.notificationAuthorizationStatus();
      if (!mounted) return;
      final wasDenied =
          current == IronwoodMigrationNotificationAuthorizationStatus.denied;
      final status = wasDenied
          ? current
          : await service.requestNotificationPermission();
      if (!mounted) return;
      if (status.allowsBackgroundMigration) {
        await _continueAfterNotificationGate();
        return;
      }
      if (status == IronwoodMigrationNotificationAuthorizationStatus.denied) {
        if (wasDenied) {
          await service.openNotificationSystemSettings();
        } else {
          // The system dialog was just dismissed, and the same button now
          // routes to Settings instead. Say so rather than looking inert.
          setState(() {
            _continueFailed = true;
          });
        }
      }
    } catch (_) {
      // Keep the Figma surface unchanged when native permission lookup fails.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmNotNow() async {
    if (_busy) return;
    final action = await showAppMobileSheet<_NotificationConfirmationAction>(
      context: context,
      builder: (sheetContext) => MobileModalScaffold(
        title: '',
        showTitle: false,
        showClose: false,
        onClose: () => Navigator.of(sheetContext).pop(),
        child: _MigrationNotificationConfirmationContent(
          busy: _busy,
          onAllow: () => Navigator.of(
            sheetContext,
          ).pop(_NotificationConfirmationAction.allow),
          onContinueWithoutNotifications: () => Navigator.of(
            sheetContext,
          ).pop(_NotificationConfirmationAction.continueWithout),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _NotificationConfirmationAction.allow:
        await _allowNotifications();
        return;
      case _NotificationConfirmationAction.continueWithout:
        await _continueAfterNotificationGate();
        return;
    }
  }

  Future<void> _continueAfterNotificationGate() async {
    if (!mounted) return;
    context.go('/migration/private/start', extra: widget.privatePlan);
  }

  @override
  Widget build(BuildContext context) {
    return _MobileIronwoodMigrationBackScope(
      onFallback: () => context.go('/migration/options'),
      child: _MigrationNotificationPrompt(
        busy: _busy,
        errorMessage: _continueFailed
            ? context.l10n.migrationMobileNotifyStillOff
            : null,
        onBack: () => context.go('/migration/options'),
        onAllow: () => unawaited(_allowNotifications()),
        onNotNow: () => unawaited(_confirmNotNow()),
      ),
    );
  }
}

enum _NotificationConfirmationAction { allow, continueWithout }

class _MigrationNotificationPrompt extends StatelessWidget {
  const _MigrationNotificationPrompt({
    this.showConfirmation = false,
    this.onBack,
    this.onAllow,
    this.onNotNow,
    this.busy = false,
    this.errorMessage,
  });

  final bool showConfirmation;
  final VoidCallback? onBack;
  final VoidCallback? onAllow;
  final VoidCallback? onNotNow;
  final bool busy;
  final String? errorMessage;

  @override
  Widget build(BuildContext context) {
    final base = _MigrationPage(
      navTitle: context.l10n.migrationMobileNotifyTitle,
      backgroundColor: const Color(0xFF007F49),
      navForegroundColor: const Color(0xFFFFFFFF),
      onBack: onBack,
      bottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (errorMessage != null) ...[
            Text(
              errorMessage!,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: const Color(0xFFFFFFFF),
              ),
            ),
            const SizedBox(height: AppSpacing.s),
          ],
          AppButton(
            key: const ValueKey('mobile_ironwood_notifications_not_now'),
            variant: AppButtonVariant.ghost,
            expand: true,
            height: 50,
            onPressed: busy ? null : onNotNow ?? () {},
            enabledBackgroundColor: const Color(0x00000000),
            pressedBackgroundColor: const Color(0x1A052C1B),
            enabledLabelColor: const Color(0xFF052C1B),
            pressedLabelColor: const Color(0xFF052C1B),
            child: Text(context.l10n.onboardingNotNow),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('mobile_ironwood_notifications_allow'),
            variant: AppButtonVariant.primary,
            expand: true,
            constrainContent: true,
            height: 50,
            onPressed: busy ? null : onAllow ?? () {},
            enabledBackgroundColor: const Color(0xFF052C1B),
            pressedBackgroundColor: GreenPrimitives.p50Dark,
            enabledLabelColor: const Color(0xFFDDEAE4),
            pressedLabelColor: const Color(0xFFDDEAE4),
            enabledBorderColor: const Color(0x1AFFFFFF),
            leading: const AppIcon(AppIcons.notificationBell, size: 20),
            child: Text(
              busy
                  ? context.l10n.commonChecking
                  : context.l10n.migrationMobileNotifyAllow,
            ),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 480;
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                children: [
                  SizedBox(
                    height: compact ? 190 : 280,
                    child: _MigrationNotificationIllustration(
                      size: compact ? 180 : 256,
                    ),
                  ),
                  Center(
                    child: SizedBox(
                      width: 310,
                      child: Text(
                        context.l10n.migrationMobileNotifyHeading,
                        textAlign: TextAlign.center,
                        style: AppTypography.displayLarge.copyWith(
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Center(
                    child: SizedBox(
                      width: 320,
                      child: Text(
                        context.l10n.migrationMobileNotifyBody,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodyMedium.copyWith(
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.base),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!showConfirmation) return base;
    return _MigrationModal(
      background: base,
      child: _MigrationNotificationConfirmationContent(
        busy: busy,
        onAllow: onAllow ?? () {},
        onContinueWithoutNotifications: () {},
      ),
    );
  }
}

class _MigrationNotificationConfirmationContent extends StatelessWidget {
  const _MigrationNotificationConfirmationContent({
    required this.busy,
    required this.onAllow,
    required this.onContinueWithoutNotifications,
  });

  final bool busy;
  final VoidCallback onAllow;
  final VoidCallback onContinueWithoutNotifications;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: AppIcon(
            AppIcons.notificationBell,
            size: 40,
            color: context.colors.icon.success,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Center(
          child: SizedBox(
            width: 260,
            child: Text(
              context.l10n.migrationMobileNotifyConfirmTitle,
              textAlign: TextAlign.center,
              style: AppTypography.bodyLarge.copyWith(
                color: context.colors.text.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: SizedBox(
            width: 280,
            child: Text(
              context.l10n.migrationMobileNotifyConfirmBody,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.primary,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.l10n.migrationMobileNotifyConfirmNote,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.primary,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          expand: true,
          constrainContent: true,
          height: 50,
          onPressed: busy ? null : onAllow,
          child: Text(context.l10n.migrationMobileNotifyAllow),
        ),
        const SizedBox(height: AppSpacing.s),
        AppButton(
          expand: true,
          constrainContent: true,
          height: 50,
          variant: AppButtonVariant.ghost,
          onPressed: busy ? null : onContinueWithoutNotifications,
          child: Text(context.l10n.migrationMobileNotifyContinueWithout),
        ),
      ],
    );
  }
}

class _MigrationNotificationIllustration extends StatelessWidget {
  const _MigrationNotificationIllustration({this.size = 256});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox.square(
        dimension: size,
        child: Image.asset(
          'assets/illustrations/ironwood_notification_bell.webp',
          fit: BoxFit.contain,
        ),
      ),
    );
  }
}
