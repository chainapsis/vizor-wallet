// l10n-ignore-file: only in builds for the NU9 test network, never shipped.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_icon.dart';
import '../../core/widgets/app_modal_card.dart';
import '../../core/widgets/app_pane_modal_overlay.dart';
import '../onboarding/import/desktop_method_selection.dart';
import '../onboarding/shared/onboarding_flow_args.dart';

/// The funded wallets of the NU9 test network, each with several copies.
class Nu9TestWallets {
  const Nu9TestWallets({required this.birthday, required this.kinds});

  final int birthday;
  final List<({String name, String use, List<String> words})> kinds;

  /// Parses the file that `scripts/nu9-devnet/run-macos.sh` writes.
  factory Nu9TestWallets.parse(String source) {
    final record = jsonDecode(source) as Map<String, dynamic>;
    return Nu9TestWallets(
      birthday: record['birthday'] as int,
      kinds: [
        for (final kind in record['wallets'] as List<dynamic>)
          (
            name: kind['name'] as String,
            use: kind['use'] as String,
            words: (kind['words'] as List<dynamic>).cast<String>(),
          ),
      ],
    );
  }

  /// Reads the wallets, or null when this build was started without them.
  static Future<Nu9TestWallets?> load() async {
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/nu9_test_wallets.json');
    return await file.exists()
        ? Nu9TestWallets.parse(await file.readAsString())
        : null;
  }
}

/// An import method that starts the ordinary import with a test wallet's words.
class Nu9TestWalletCard extends StatefulWidget {
  const Nu9TestWalletCard({
    required this.birthdayRoute,
    this.load = Nu9TestWallets.load,
    super.key,
  });

  final String birthdayRoute;
  final Future<Nu9TestWallets?> Function() load;

  @override
  State<Nu9TestWalletCard> createState() => _Nu9TestWalletCardState();
}

class _Nu9TestWalletCardState extends State<Nu9TestWalletCard> {
  late final _wallets = widget.load();

  /// Asks for a wallet and goes on to the birthday step with its words.
  Future<void> _pick(Nu9TestWallets wallets) async {
    final words = await showGeneralDialog<String>(
      context: context,
      barrierColor: const Color(0x00000000),
      pageBuilder: (context, _, _) => Material(
        type: MaterialType.transparency,
        child: Stack(children: [Nu9TestWalletPicker(wallets: wallets)]),
      ),
    );
    if (words == null || !mounted) return;
    context.go(
      widget.birthdayRoute,
      extra: ImportBirthdayArgs(
        mnemonic: words,
        initialBirthdayHeight: wallets.birthday,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _wallets,
    builder: (context, snapshot) {
      final wallets = snapshot.data;
      if (wallets == null) return const SizedBox.shrink();
      return DesktopMethodSelectionCard(
        iconName: AppIcons.wallet,
        title: 'NU9 test wallet',
        description: 'A funded wallet of the test network',
        onPressed: () => _pick(wallets),
      );
    },
  );
}

/// Lists the test wallets and pops with the words of the chosen copy.
class Nu9TestWalletPicker extends StatefulWidget {
  const Nu9TestWalletPicker({required this.wallets, super.key});

  final Nu9TestWallets wallets;

  @override
  State<Nu9TestWalletPicker> createState() => _Nu9TestWalletPickerState();
}

class _Nu9TestWalletPickerState extends State<Nu9TestWalletPicker> {
  int _copy = 0;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final kinds = widget.wallets.kinds;
    final copies = kinds.first.words.length;
    return AppPaneModalOverlay(
      onDismiss: () => Navigator.of(context).pop(),
      child: AppModalCard(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'NU9 test wallets',
              style: AppTypography.bodyLarge.copyWith(
                color: colors.text.accent,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Everyone shares these. Take a copy on the network\'s page first, '
              'then pick the same number here.',
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (var copy = 0; copy < copies; copy++)
                  AppButton(
                    onPressed: () => setState(() => _copy = copy),
                    variant: copy == _copy
                        ? AppButtonVariant.primary
                        : AppButtonVariant.ghost,
                    size: AppButtonSize.small,
                    child: Text('${copy + 1}'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final kind in kinds)
                    AppButton(
                      onPressed: () =>
                          Navigator.of(context).pop(kind.words[_copy]),
                      variant: AppButtonVariant.ghost,
                      height: 52,
                      expand: true,
                      constrainContent: true,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(kind.name),
                          Text(
                            kind.use,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.bodySmall.copyWith(
                              color: colors.text.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
