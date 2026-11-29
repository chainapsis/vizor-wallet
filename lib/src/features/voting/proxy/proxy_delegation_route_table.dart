import 'package:flutter/cupertino.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../screens/mobile/mobile_voting_screens.dart';
import '../voting_routes.dart';
import 'proxy_delegation_routes.dart';
import 'screens/proxy_allocation_screen.dart';
import 'screens/proxy_delegate_directory_screen.dart';

/// Wraps a voting screen in the router's account guard.
typedef ProxyRouteGuard = Widget Function(Widget child);

/// Desktop routes for the delegator screens: choosing delegates and the
/// split, which return to the round's questions. Registered only when
/// the dormant flag is on.
List<GoRoute> proxyDelegationDesktopRoutes({required ProxyRouteGuard guard}) {
  /// A guarded route showing [view] in the app's desktop pane at [path].
  GoRoute route(String path, Widget Function(String roundId) view) => GoRoute(
    path: path,
    builder: (_, state) => guard(
      AppDesktopShell(
        sidebar: const AppMainSidebar(),
        pane: AppDesktopPane(
          padding: EdgeInsets.zero,
          child: view(_roundId(state)),
        ),
      ),
    ),
  );
  return [
    route(
      kProxyDelegateDirectoryPath,
      (roundId) => ProxyDelegateDirectoryView(
        roundId: roundId,
        showDesktopToolbar: true,
      ),
    ),
    route(
      kProxyAllocationPath,
      (roundId) =>
          ProxyAllocationView(roundId: roundId, showDesktopToolbar: true),
    ),
  ];
}

/// Mobile routes for the delegator screens; see
/// [proxyDelegationDesktopRoutes]. Registered only when the dormant flag is
/// on.
List<GoRoute> proxyDelegationMobileRoutes({required ProxyRouteGuard guard}) {
  /// A guarded Cupertino page showing [view] under [title] at [path].
  GoRoute route(
    String path,
    String Function(AppLocalizations) title,
    Widget Function(String roundId) view,
  ) => GoRoute(
    path: path,
    pageBuilder: (_, state) {
      final roundId = _roundId(state);
      return CupertinoPage(
        key: state.pageKey,
        child: guard(
          Builder(
            builder: (context) => MobileVotingScaffold(
              title: title(context.l10n),
              fallbackPath: votingPollRoute(roundId),
              child: view(roundId),
            ),
          ),
        ),
      );
    },
  );
  return [
    route(
      kProxyDelegateDirectoryPath,
      (l10n) => l10n.proxyDirectoryTitle,
      (roundId) => ProxyDelegateDirectoryView(
        roundId: roundId,
        showDesktopToolbar: false,
      ),
    ),
    route(
      kProxyAllocationPath,
      (l10n) => l10n.proxyAllocationTitle,
      (roundId) =>
          ProxyAllocationView(roundId: roundId, showDesktopToolbar: false),
    ),
  ];
}

/// The `roundId` path parameter.
String _roundId(GoRouterState state) => state.pathParameters['roundId'] ?? '';
