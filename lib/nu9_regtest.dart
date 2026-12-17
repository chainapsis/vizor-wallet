// Alternate Linux entry point. Production builds never import the NU9 driver.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart' show initializeZcashWalletRuntime;
import 'src/core/l10n/app_language.dart';
import 'src/core/l10n/locale_typography.dart';
import 'src/core/logging/log_redaction.dart';
import 'src/core/theme/app_theme_host.dart';
import 'src/core/theme/legacy_material_theme.dart';
import 'src/features/nu9/copy.dart';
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
  final catalog = DemoCopy.parse(
    await File.fromUri(
      File(Platform.resolvedExecutable).parent.uri.resolve('libexec/nu9.json'),
    ).readAsString(),
  );
  final wallet = await Nu9Wallet.open();
  runApp(
    ProviderScope(
      overrides: [privacyModeProvider.overrideWith(RegtestPrivacy.new)],
      child: DemoCopy(
        catalog: catalog,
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
  bool _copied = false;
  bool _registrationOnly = false;
  Timer? _timer;
  GlobalKey _action = GlobalKey();
  GlobalKey _copy = GlobalKey();
  final _share = GlobalKey();
  final _details = GlobalKey();
  final _feeRow = GlobalKey();
  Evidence? _data;

  @override
  void initState() {
    super.initState();
    unawaited(_advance());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // The recorder clicks real, rendered controls. Report their centres instead
  // of hard-coding positions that depend on the label, font and layout.
  List<int> _center(GlobalKey key, {bool trailingIcon = false}) {
    final box = key.currentContext!.findRenderObject()! as RenderBox;
    final local = trailingIcon
        ? Offset(box.size.width - 16, box.size.height / 2)
        : box.size.center(Offset.zero);
    final point =
        box.localToGlobal(local) *
        View.of(key.currentContext!).devicePixelRatio;
    return [point.dx.round(), point.dy.round()];
  }

  Future<void> _advance({bool register = false}) async {
    if (_busy || _failed) return;
    _timer?.cancel();
    setState(() => _busy = true);
    var index = _case;
    var step = _step + 1;
    if (register) {
      // The manual shortcut skips the first payment. Later scenarios rely
      // on that payment, so this path ends after the short address is ready.
      _registrationOnly = true;
      index = Scenario.relay.index;
      step = 0;
    } else if (step == Scenario.values[index].steps.length) {
      index = _registrationOnly ? Scenario.values.length : index + 1;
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
        _copied = false;
        _action = GlobalKey();
        _copy = GlobalKey();
      });
      // Allow-list the evidence sent to the X11 runner. No links, seeds or
      // account payloads are ever written to its log.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final payload = paymentPayload(stage, data);
      // Some screens present an earlier result. Count network traffic only
      // at the operation that produced it, even when the review reuses it.
      final reused =
          stage == Stage.short ||
          stage == Stage.history ||
          stage == Stage.registerReview ||
          (stage == Stage.lookup && scenario == Scenario.contact);
      final evidence = {
        'case': scenario.id,
        'step': step,
        'stage': stage.name,
        'owner': scenario.owner(stage).name,
        if (!stage.automatic) 'action': _center(_action),
        if (stage.hasCopy) 'copy': _center(_copy),
        if (stage.isQr &&
            (scenario == Scenario.full || scenario == Scenario.relay))
          'share': _center(_share),
        if (_details.currentContext != null) 'details': _center(_details),
        if (stage == Stage.quote)
          'feeInfo': _center(_feeRow, trailingIcon: true),
        'last': step == scenario.steps.length - 1,
        if (payload != null) 'qrSha256': sha256.convert(payload).toString(),
        for (final key in const [
          'tip',
          'tipHash',
          'height',
          'txid',
          'amount',
          'card',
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
          'confirmations',
          'selfCheck',
          'variant',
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
        if (!reused)
          for (final field in const [
            'queries',
            'registryRequests',
            'discoveryRequests',
            'overflowRequests',
            'registryHttp',
            'relaySubmissions',
          ])
            if (data.containsKey(field)) field: data[field],
      };
      stdout.writeln(
        'NU9_FRAME ${jsonEncode(evidence)}',
      ); // l10n-ignore: runner protocol
      if (stage.automatic) {
        _timer = Timer(const Duration(milliseconds: 4000), _advance);
      }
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
      return Scaffold(
        body: Center(child: Text(context.demo(DemoLabel.stopped))),
      );
    }
    if (_data == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Nu9Screen(
      scenario: Scenario.values[_case],
      step: _step,
      data: _data!,
      onNext: _advance,
      onRegister: () => _advance(register: true),
      actionKey: _action,
      copyKey: _copy,
      shareKey: _share,
      detailsKey: _details,
      onDetailsChanged: (open) {
        final changed = {'open': open, 'control': _center(_details)};
        stdout.writeln('NU9_DETAILS ${jsonEncode(changed)}');
      },
      feeKey: _feeRow,
      onFeeOpened: () {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            stdout.writeln('NU9_FEE ${jsonEncode(_center(_action))}');
          }
        });
      },
      copied: _copied,
      copyGift: widget.wallet.copyGift,
      share: SharePlus.instance.share,
      onCopied: () {
        setState(() => _copied = true);
        stdout.writeln(
          'NU9_COPIED ${Scenario.values[_case].steps[_step].name}',
        );
      },
      busy: _busy,
    );
  }
}
