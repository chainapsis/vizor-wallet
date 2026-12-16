// Alternate Linux entry point. Production builds never import the NU9 driver.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart' show initializeZcashWalletRuntime;
import 'src/core/l10n/app_language.dart';
import 'src/core/l10n/l10n.dart';
import 'src/core/l10n/locale_typography.dart';
import 'src/core/logging/log_redaction.dart';
import 'src/core/theme/app_theme_host.dart';
import 'src/core/theme/legacy_material_theme.dart';
import 'src/features/nu9/flow.dart';
import 'src/features/nu9/screen.dart';
import 'src/features/nu9/wallet.dart';
import 'src/providers/privacy_mode_provider.dart';

/// The disposable installation does not read or change the host's keyring.
class RegtestPrivacy extends PrivacyModeNotifier {
  @override
  bool build() => false;
  @override
  Future<void> toggle() async {
    state = !state;
  }
}

Future<void> main() async {
  checkRegtest();
  installLogRedaction();
  await initializeZcashWalletRuntime();
  await windowManager.setSize(const Size(1620, 1080));
  await windowManager.setPosition(Offset.zero);
  final wallet = await Nu9Wallet.open();
  runApp(
    ProviderScope(
      overrides: [privacyModeProvider.overrideWith(RegtestPrivacy.new)],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        supportedLocales: appSupportedLocales(),
        localizationsDelegates: appLocalizationsDelegates,
        theme: buildLegacyDarkTheme(),
        builder: (_, child) => AppThemeHost(
          themeMode: ThemeMode.dark,
          child: LocaleTypography(child: child!),
        ),
        home: _Session(wallet),
      ),
    ),
  );
}

class _Session extends StatefulWidget {
  const _Session(this.wallet);
  final Nu9Wallet wallet;
  @override
  State<_Session> createState() => _SessionState();
}

class _SessionState extends State<_Session> {
  int _case = 0;
  int _step = -1;
  bool _busy = false;
  bool _failed = false;
  Evidence? _data;

  @override
  void initState() {
    super.initState();
    unawaited(_advance());
  }

  Future<void> _advance() async {
    if (_busy || _failed) return;
    setState(() => _busy = true);
    var index = _case;
    var step = _step + 1;
    if (step == Scenario.values[index].steps.length) {
      index++;
      step = 0;
    }
    try {
      if (index == Scenario.values.length) {
        await widget.wallet.close();
        stdout.writeln('NU9_DONE');
        await stdout.flush();
        // Match SigningShutdownHost on Linux. Destroying the GTK window
        // during presentation tears down Flutter's implicit view too early.
        exit(0);
      }
      final scenario = Scenario.values[index];
      final stage = scenario.steps[step];
      final data = await widget.wallet.perform(scenario, stage);
      if (!mounted) return;
      setState(() {
        _case = index;
        _step = step;
        _data = data;
        _busy = false;
      });
      // Allow-list the evidence sent to the X11 runner. No links, seeds or
      // account payloads are ever written to its log.
      await WidgetsBinding.instance.endOfFrame;
      final payload = paymentPayload(stage, data);
      final evidence = {
        'case': scenario.id,
        'step': step,
        'stage': stage.name,
        'last': step == scenario.steps.length - 1,
        if (payload != null) 'qrSha256': sha256.convert(payload).toString(),
        for (final key in const [
          'tip',
          'tipHash',
          'height',
          'txid',
          'amount',
          'balance',
          'fee',
          'bytes',
          'keyBytes',
          'keyActionBytes',
          'registered',
          'boundary',
          'count',
          'rowEntries',
          'overflowEntries',
          'expectedNotes',
          'pending',
          'registration',
          'extra',
          'index',
          'outputs',
          'rank',
          'depth',
          'keys',
          'queries',
          'registryRequests',
          'discoveryRequests',
          'overflowRequests',
          'confirmations',
          'selfCheck',
          'variant',
          'registryHttp',
          'relaySubmissions',
          'counter',
          'tag',
          'erased',
          'spans',
          'notes',
          'transactions',
          'registry',
          'discovery',
          'parity',
          'rejected',
          'logical',
          'marginal',
          'legacy',
          'pq',
          'change',
          'bits',
          'fork',
          'orphan',
          'funding',
          'padding',
        ])
          if (data.containsKey(key)) key: data[key],
      };
      stdout.writeln(
        'NU9_FRAME ${jsonEncode(evidence)}',
      ); // l10n-ignore: runner protocol
    } catch (error, trace) {
      stderr.writeln(
        'NU9_FAILED ${error.runtimeType} at $index / $step\n$trace', // l10n-ignore: runner diagnostic
      );
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Scaffold(body: Center(child: Text(context.l10n.nu9LabelStopped)));
    }
    if (_data == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Nu9Screen(
      scenario: Scenario.values[_case],
      step: _step,
      data: _data!,
      onNext: _advance,
      busy: _busy,
    );
  }
}
