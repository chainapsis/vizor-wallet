// l10n-ignore-file: developer-only demo screen, never shipped.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/formatting/sync_status_label.dart' show withTabularFigures;
import '../../core/l10n/app_language.dart';
import '../../core/layout/app_form_factor.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_theme_host.dart';
import '../../core/theme/legacy_material_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_segmented_control.dart';
import '../../rust/api/hw_demo.dart';
import '../../services/native_screen_awake.dart';
import '../../services/qr_scanner.dart';
import '../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../keystone/widgets/keystone_signing_qr.dart';

const _isPhone = kAppFormFactor == AppFormFactor.mobile;

/// The demo app: one screen, Vizor's theme, no wallet state of its own.
class HwDemoApp extends StatelessWidget {
  const HwDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vizor hardware wallet demo',
      debugShowCheckedModeBanner: false,
      theme: buildLegacyLightTheme(),
      darkTheme: buildLegacyDarkTheme(),
      themeMode: ThemeMode.dark,
      supportedLocales: appSupportedLocales(),
      localizationsDelegates: appLocalizationsDelegates,
      builder: (context, child) =>
          AppThemeHost(themeMode: ThemeMode.dark, child: child!),
      home: const HwDemoScreen(),
    );
  }
}

/// Wallet, Keystone and demo chain side by side, with the step log, or one at a
/// time on a phone. Every action goes to Rust as one string and comes back as a
/// JSON snapshot.
class HwDemoScreen extends StatefulWidget {
  const HwDemoScreen({super.key});

  @override
  State<HwDemoScreen> createState() => _HwDemoScreenState();
}

class _HwDemoScreenState extends State<HwDemoScreen> {
  /// A folder that stands in for the camera, for runs against the Keystone
  /// simulator: the request's frames go to `vizor_out.txt`, and the frames the
  /// simulator shows are read from `sim_out.txt`.
  static const _bridgeDir = String.fromEnvironment('VIZOR_E2E_QR_BRIDGE_DIR');

  Map<String, dynamic>? _snapshot;
  String? _busy = 'Compiling the circuits';
  String? _error;
  Timer? _bridge;
  String? _bridgeRequest;
  DateTime _bridgeShownAt = DateTime.now();
  String? _bridgeReply;

  /// How much of the Keystone's reply has been scanned, in percent. The scanner
  /// covers the panel that shows it, and doesn't rebuild with this screen.
  final _scanned = ValueNotifier(0);

  /// The panel a phone shows: wallet, Keystone, chain or log.
  int _panel = 0;

  @override
  void initState() {
    super.initState();
    _open();
    // The Keystone's proof and scanning it back both outlast the auto-lock.
    if (_isPhone) unawaited(const NativeScreenAwakeBridge().setEnabled(true));
    if (_bridgeDir.isNotEmpty) {
      _bridge = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _pollBridge(),
      );
    }
  }

  @override
  void dispose() {
    _bridge?.cancel();
    _scanned.dispose();
    super.dispose();
  }

  /// Writes a new request's frames to the bridge, and passes on a reply the
  /// simulator showed after it.
  Future<void> _pollBridge() async {
    final keystone = _snapshot?['keystone'] as Map<String, dynamic>?;
    final frames = (keystone?['frames'] as List?)?.join('\n') ?? '';
    if (_busy != null || frames.isEmpty) return;
    if (frames != _bridgeRequest) {
      await File('$_bridgeDir/vizor_out.txt').writeAsString('$frames\n');
      _bridgeRequest = frames;
      _bridgeShownAt = DateTime.now();
      return;
    }
    final reply = File('$_bridgeDir/sim_out.txt');
    if (!reply.existsSync() ||
        !reply.lastModifiedSync().isAfter(_bridgeShownAt)) {
      return;
    }
    final text = await reply.readAsString();
    if (text.trim().isEmpty || text == _bridgeReply) return;
    _bridgeReply = text;
    await _run('qr:$text', 'Reading the Keystone reply');
    await _finishReply();
  }

  /// Lets the wallet prove and the node verify once the Keystone's whole reply is
  /// in. Frames that overlap the last one can each call this, and only the first
  /// starts the work.
  Future<void> _finishReply() async {
    final busy = _snapshot?['keystone']?['public_key'] == null
        ? 'Finishing the pairing'
        : '$_walletName is proving, node is verifying';
    if (_snapshot?['awaiting'] != 'phone' || _busy == busy) return;
    await _run('phone_continue', busy);
  }

  /// Opens the camera to scan the Keystone's reply, until the phone has all of it.
  Future<void> _scanReply() async {
    final seen = <String>{};
    _scanned.value = _snapshot?['keystone']?['progress'] as int? ?? 0;
    await showDialog<void>(
      context: context,
      builder: (dialog) => Dialog(
        insetPadding: const EdgeInsets.all(AppSpacing.sm),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: MobileScanner(
                  controller: MobileScannerController(
                    formats: QrScanner.formats,
                    detectionSpeed: QrScanner.detectionSpeed,
                  ),
                  onDetect: (capture) async {
                    for (final barcode in capture.barcodes) {
                      final frame = barcode.rawValue;
                      if (frame == null || !seen.add(frame)) continue;
                      if (_snapshot?['awaiting'] != 'device') break;
                      await _run('qr:$frame', 'Reading the Keystone reply');
                      if (!mounted) return;
                      _scanned.value =
                          _snapshot?['keystone']?['progress'] as int? ?? 0;
                    }
                    if (_snapshot?['awaiting'] == 'device') return;
                    // Captures overlap, so the first to finish has closed the scanner
                    // by the time the rest get here.
                    if (dialog.mounted &&
                        (ModalRoute.of(dialog)?.isCurrent ?? false)) {
                      Navigator.of(dialog).pop();
                    }
                    await _finishReply();
                  },
                ),
              ),
              ValueListenableBuilder(
                valueListenable: _scanned,
                builder: (_, percent, _) => _ScanProgress(percent: percent),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Opens the demo in the app's support folder.
  Future<void> _open() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final json = await hwDemoOpen(
        dir: '${dir.path}${Platform.pathSeparator}hw_demo',
      );
      setState(() => _snapshot = jsonDecode(json) as Map<String, dynamic>);
    } catch (error) {
      setState(() => _error = '$error');
    } finally {
      setState(() => _busy = null);
    }
  }

  /// Runs `action` in Rust while showing `busy`.
  Future<void> _run(String action, String busy) async {
    setState(() {
      _busy = busy;
      _error = null;
    });
    try {
      final json = await hwDemoRun(action: action);
      setState(() {
        final snapshot = jsonDecode(json) as Map<String, dynamic>;
        _snapshot = snapshot;
        _panel =
            snapshot['awaiting'] == 'device' ||
                (snapshot['awaiting'] == 'phone' &&
                    snapshot['keystone']['kind'] == 'qr')
            ? 1
            : action.startsWith('negative:')
            ? 3
            : 0;
      });
    } catch (error) {
      setState(() => _error = '$error');
    } finally {
      // A late camera frame must not end the step that came after it.
      if (_busy == busy) setState(() => _busy = null);
    }
  }

  /// The wallet's name for this platform, from the Rust side.
  String get _walletName => _snapshot?['wallet_name'] as String? ?? 'Wallet';

  /// Confirms on the Keystone, then lets the phone finish.
  Future<void> _confirm() async {
    await _run('device_confirm', 'Keystone is signing');
    if (_snapshot?['awaiting'] == 'phone') {
      await _run(
        'phone_continue',
        '$_walletName is proving, node is verifying',
      );
    }
  }

  /// Rejects on the Keystone, then lets the phone see it.
  Future<void> _reject() async {
    await _run('device_reject', 'Keystone is rejecting');
    if (_snapshot?['awaiting'] == 'phone') {
      await _run('phone_continue', '$_walletName is reading the response');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final snapshot = _snapshot;
    final idle = _busy == null && snapshot?['awaiting'] == null;
    final qr = snapshot?['keystone']?['kind'] == 'qr';
    return Scaffold(
      backgroundColor: colors.background.window,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(
              busy: _busy,
              error: _error,
              onParts: snapshot == null ? null : () => _showParts(snapshot),
              qr: qr,
              onReset: idle
                  ? () => _run(qr ? 'reset:qr' : 'reset', 'Starting over')
                  : null,
              onSwitch: _busy == null
                  ? () => _run(qr ? 'reset' : 'reset:qr', 'Starting over')
                  : null,
            ),
            Expanded(
              child: snapshot == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.sm,
                        0,
                        AppSpacing.sm,
                        AppSpacing.sm,
                      ),
                      child: _panels(snapshot, idle: idle, qr: qr),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// The four panels side by side, or the selected one on a phone.
  Widget _panels(
    Map<String, dynamic> snapshot, {
    required bool idle,
    required bool qr,
  }) {
    final keystone = snapshot['keystone'] as Map<String, dynamic>;
    final wallet = _PhonePanel(
      snapshot: snapshot,
      onAction: idle ? _run : null,
    );
    final device = qr
        ? _QrKeystonePanel(
            keystone: keystone,
            loading: snapshot['awaiting'] == 'phone' ? _busy : null,
            onScan: _busy == null ? _scanReply : null,
            onCancel: _busy == null
                ? () => _run('phone_cancel', 'Cancelling the request')
                : null,
          )
        : _KeystonePanel(
            keystone: keystone,
            onConfirm: _busy == null ? _confirm : null,
            onReject: _busy == null ? _reject : null,
          );
    final chain = _ChainPanel(chain: snapshot['chain'] as Map<String, dynamic>);
    final log = _LogPanel(log: snapshot['log'] as List);
    if (_isPhone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSegmentedControl<int>(
            height: 44,
            selected: _panel,
            onChanged: (panel) => setState(() => _panel = panel),
            segments: [
              for (final (i, label) in [
                _walletName,
                'Keystone',
                'Chain',
                'Log',
              ].indexed)
                AppSegment(value: i, label: label),
            ],
          ),
          const SizedBox(height: AppSpacing.s),
          Expanded(child: [wallet, device, chain, log][_panel]),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 380, child: wallet),
        const SizedBox(width: AppSpacing.s),
        SizedBox(width: 340, child: device),
        const SizedBox(width: AppSpacing.s),
        Expanded(child: chain),
        const SizedBox(width: AppSpacing.s),
        SizedBox(width: 460, child: log),
      ],
    );
  }

  /// Shows what is real, what is a stand-in, and the pins and circuits.
  void _showParts(Map<String, dynamic> snapshot) {
    showDialog<void>(
      context: context,
      builder: (context) {
        final colors = context.colors;
        final parts = snapshot['parts'] as List;
        final circuits = snapshot['circuits'] as List;
        final pins = snapshot['pins'] as List;
        final profile = snapshot['profile'] as Map<String, dynamic>;
        return Dialog(
          backgroundColor: colors.background.raised,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820, maxHeight: 760),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: ListView(
                children: [
                  _Title('Real and stand-in'),
                  for (final part in parts)
                    _PartRow(part: part as Map<String, dynamic>),
                  const SizedBox(height: AppSpacing.md),
                  _Title('Circuits'),
                  for (final circuit in circuits)
                    _Fact(
                      (circuit as Map)['name'] as String,
                      '${circuit['digest']}, compiled in ${circuit['compile_ms']} ms',
                    ),
                  _Fact(
                    'Bonsai profile',
                    '${profile['name']}: public key ${profile['public_key_bytes']} B, signature ${profile['signature_bytes']} B',
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _Title('Pins'),
                  for (final pin in pins)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
                      child: SelectableText(
                        pin as String,
                        style: AppTypography.codeSmall.copyWith(
                          color: colors.text.secondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.busy,
    required this.error,
    required this.qr,
    required this.onParts,
    required this.onReset,
    required this.onSwitch,
  });

  final String? busy;
  final String? error;
  final bool qr;
  final VoidCallback? onParts;
  final VoidCallback? onReset;
  final VoidCallback? onSwitch;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Hardware wallet key switch demo',
          style: AppTypography.headlineSmall.copyWith(
            color: colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          error ??
              busy?.let((label) => '$label…') ??
              'Real circuits, verifiers, transaction format and note encryption. The chain is a stand-in, and the Keystone is ${qr ? 'a real one over QR' : 'virtual'}.',
          style: AppTypography.bodySmall.copyWith(
            color: error != null
                ? colors.text.destructive
                : colors.text.secondary,
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (busy != null)
          const Padding(
            padding: EdgeInsets.only(right: AppSpacing.xs),
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        AppButton(
          onPressed: onParts,
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.small,
          child: const Text('What’s real'),
        ),
        AppButton(
          onPressed: onSwitch,
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.small,
          child: Text(qr ? 'Use the virtual Keystone' : 'Use a real Keystone'),
        ),
        AppButton(
          onPressed: onReset,
          variant: AppButtonVariant.ghost,
          size: AppButtonSize.small,
          child: const Text('Start over'),
        ),
      ],
    );
    if (_isPhone) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            title,
            const SizedBox(height: AppSpacing.s),
            actions,
          ],
        ),
      );
    }
    return Padding(
      // Clears the macOS traffic lights over the full-size content view.
      padding: const EdgeInsets.fromLTRB(
        96,
        AppSpacing.s,
        AppSpacing.sm,
        AppSpacing.s,
      ),
      child: Row(
        children: [
          Expanded(child: title),
          actions,
        ],
      ),
    );
  }
}

class _PhonePanel extends StatelessWidget {
  const _PhonePanel({required this.snapshot, required this.onAction});

  final Map<String, dynamic> snapshot;
  final Future<void> Function(String action, String busy)? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final wallet = snapshot['wallet'] as Map<String, dynamic>;
    final paired = wallet['paired'] == true;
    final walletName = snapshot['wallet_name'] as String;
    final switched = wallet['switched'] == true;
    final late = wallet['has_late_note'] == true;
    final oldNotes = wallet['old_notes'] as int;
    final newNotes = wallet['new_notes'] as int;
    bool confirmed(String payment) => (snapshot['chain']['blocks'] as List).any(
      (block) => (block['label'] as String).startsWith(payment),
    );
    final many = wallet['starting_notes'] as int;
    final run = onAction;
    final steps = [
      (
        'Pair the Keystone',
        'The device shares its viewing key, s and Bonsai public key. Never sk.',
        'pair',
        'Showing the pairing request',
        !paired,
        paired,
      ),
      (
        'Key switch',
        'Moves all $many old notes to this device\'s new address. Device proves once that it holds sk. $walletName proves one JoinSplit per ten notes.',
        'key_switch',
        '$walletName is building the key switch',
        paired && !switched && oldNotes > 0,
        switched,
      ),
      (
        'Pay Bob 3 ZEC',
        'One Bonsai signature from the device. $walletName proves everything else.',
        'pay_bob_3',
        '$walletName is building the payment',
        switched,
        confirmed('Payment 1'),
      ),
      (
        'Alice sends 2 ZEC to the old address',
        'Her software wallet does the same as this one: its own key switch first, then the same payment proof. The note arrives at an address from before the switch.',
        'alice_late_note',
        'Alice is paying',
        switched && oldNotes == 0,
        late,
      ),
      (
        'Key switch again',
        'A payment can\'t spend a note at an old address, so the late note moves first. The device proves again, and C is new, so nothing links the two switches.',
        'key_switch',
        '$walletName is building the key switch',
        switched && oldNotes > 0,
        late && oldNotes == 0,
      ),
      (
        'Pay Bob 4 ZEC',
        'Spends the late note from the new address.',
        'pay_bob_4',
        '$walletName is building the payment',
        late && oldNotes == 0,
        confirmed('Payment 2'),
      ),
    ];
    return _Panel(
      title: walletName,
      subtitle:
          'Vizor. Holds the viewing key, s and the Bonsai public key, never sk.',
      child: ListView(
        children: [
          Text(
            wallet['balance'] as String,
            style: withTabularFigures(
              AppTypography.headlineMedium,
            ).copyWith(color: colors.text.accent),
          ),
          const SizedBox(height: AppSpacing.xs),
          _Fact('Old address', wallet['old_address'] as String? ?? '-'),
          _Fact('Still at old addresses', wallet['old_balance'] as String),
          _Fact('New address', wallet['new_address'] as String? ?? '-'),
          _Fact('Bonsai public key', wallet['public_key'] as String? ?? '-'),
          _Fact("Alice's balance", wallet['alice_balance'] as String? ?? '-'),
          const SizedBox(height: AppSpacing.sm),
          for (final waiting in wallet['waiting'] as List)
            _WaitingCard(
              waiting: waiting as Map<String, dynamic>,
              onContinue: run == null
                  ? null
                  : () => run(
                      'continue:${waiting['id']}',
                      'Continuing the transaction',
                    ),
              onCancel: run == null || waiting['can_cancel'] != true
                  ? null
                  : () => run(
                      'cancel:${waiting['id']}',
                      'Cancelling the transaction',
                    ),
            ),
          _Title('Flow'),
          for (final (i, step) in steps.indexed)
            _StepRow(
              number: i + 1,
              title: step.$1,
              detail: step.$2,
              done: step.$6,
              onPressed: step.$5 && run != null
                  ? () => run(step.$3, step.$4)
                  : null,
            ),
          const SizedBox(height: AppSpacing.sm),
          _Title('Many notes'),
          _ActionRow(
            title: 'Pay Bob everything',
            detail:
                'Right after the key switch, that\'s all the ZEC from the $many old notes. The log ends with a timing summary for the payment, and one for the key switch and the payment together.',
            label: 'Run',
            onPressed: newNotes > 0 && run != null
                ? () => run('pay_all', '$walletName is building the payment')
                : null,
          ),
          const SizedBox(height: AppSpacing.sm),
          _Title('JoinSplit sizes'),
          for (final size in (wallet['sizes'] as List).cast<int>()) ...[
            _ActionRow(
              title: 'Alice sends $size notes of 1 ZEC',
              detail:
                  'One ${size}x$size payment JoinSplit to the wallet\'s second address. The demo chain gives her the ZEC first.',
              label: 'Run',
              onPressed: paired && run != null
                  ? () => run(
                      'small_notes:$size',
                      'Alice is paying. The ${size}x$size circuit compiles first unless the last proof used it',
                    )
                  : null,
            ),
            _ActionRow(
              title: 'Pay Bob from $size notes',
              detail:
                  'One ${size}x$size payment JoinSplit spends the wallet\'s $size smallest, all but the fee. One Bonsai signature from the device.',
              label: 'Run',
              onPressed: newNotes >= size && run != null
                  ? () => run(
                      'pay_small:$size',
                      '$walletName is building the payment. The ${size}x$size circuit compiles first unless the last proof used it',
                    )
                  : null,
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          _Title('Notes'),
          for (final note in (wallet['notes'] as List).reversed)
            _NoteRow(note: note as Map<String, dynamic>),
          const SizedBox(height: AppSpacing.sm),
          _Title('Negative cases'),
          for (final case_ in snapshot['negatives'] as List)
            _ActionRow(
              title: '${case_['id']}. ${case_['title']}',
              detail: case_['detail'] as String,
              label: 'Try',
              secondary: true,
              onPressed: case_['available'] == true && run != null
                  ? () => run(
                      'negative:${case_['id']}',
                      'Running negative case ${case_['id']}',
                    )
                  : null,
            ),
        ],
      ),
    );
  }
}

/// A transaction that was under way when the app closed. Its notes stay reserved until
/// it's finished or cancelled.
class _WaitingCard extends StatelessWidget {
  const _WaitingCard({
    required this.waiting,
    required this.onContinue,
    required this.onCancel,
  });

  final Map<String, dynamic> waiting;
  final VoidCallback? onContinue;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.s),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        border: Border.all(color: colors.border.strong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Unfinished: ${waiting['step']}',
            style: AppTypography.labelLarge.copyWith(
              color: colors.text.primary,
            ),
          ),
          Text(
            '${waiting['detail']} Its notes stay reserved.',
            style: AppTypography.bodyExtraSmall.copyWith(
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  onPressed: onCancel,
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.small,
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: AppButton(
                  onPressed: onContinue,
                  size: AppButtonSize.small,
                  child: const Text('Continue'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.number,
    required this.title,
    required this.detail,
    required this.done,
    required this.onPressed,
  });

  final int number;
  final String title;
  final String detail;
  final bool done;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: done
                ? Icon(Icons.check_circle, size: 18, color: colors.text.success)
                : Text(
                    '$number',
                    style: AppTypography.labelMedium.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.primary,
                  ),
                ),
                Text(
                  detail,
                  style: AppTypography.bodyExtraSmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            onPressed: onPressed,
            size: AppButtonSize.small,
            child: const Text('Run'),
          ),
        ],
      ),
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow({required this.note});

  final Map<String, dynamic> note;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final spent = note['spent'] == true;
    final late = note['late'] == true;
    final style = withTabularFigures(AppTypography.bodySmall).copyWith(
      color: spent ? colors.text.muted : colors.text.primary,
      decoration: spent ? TextDecoration.lineThrough : null,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: Text('#${note['position']}', style: style),
          ),
          Expanded(child: Text(note['value'] as String, style: style)),
          Text(
            [
              note['address'] as String,
              if (late) 'late',
              if (note['reserved'] == true) 'reserved',
              if (spent) 'spent',
            ].join(' · '),
            style: AppTypography.bodyExtraSmall.copyWith(
              color: late ? colors.text.warning : colors.text.secondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// A titled action that can run any number of times, with its button.
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.title,
    required this.detail,
    required this.label,
    required this.onPressed,
    this.secondary = false,
  });

  final String title;
  final String detail;
  final String label;
  final VoidCallback? onPressed;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.primary,
                  ),
                ),
                Text(
                  detail,
                  style: AppTypography.bodyExtraSmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            onPressed: onPressed,
            variant: secondary
                ? AppButtonVariant.secondary
                : AppButtonVariant.primary,
            size: AppButtonSize.small,
            child: Text(label),
          ),
        ],
      ),
    );
  }
}

class _KeystonePanel extends StatelessWidget {
  const _KeystonePanel({
    required this.keystone,
    required this.onConfirm,
    required this.onReject,
  });

  final Map<String, dynamic> keystone;
  final VoidCallback? onConfirm;
  final VoidCallback? onReject;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final review = keystone['review'] as Map<String, dynamic>?;
    final error = review?['error'] as String?;
    return _Panel(
      title: 'Keystone',
      subtitle: 'Virtual device. Holds the seed. Recomputes SigHash itself.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: colors.background.ground,
                borderRadius: BorderRadius.circular(AppRadii.large),
                border: Border.all(
                  color: review == null
                      ? colors.border.subtle
                      : colors.border.strong,
                  width: 2,
                ),
              ),
              child: review == null
                  ? Center(
                      child: Text(
                        'Waiting for a QR request.\n\nRequests and responses are the exact QR payload bytes, so a Keystone simulator or ForgeBox can take this place.',
                        textAlign: TextAlign.center,
                        style: AppTypography.bodySmall.copyWith(
                          color: colors.text.secondary,
                        ),
                      ),
                    )
                  : ListView(
                      children: [
                        Text(
                          review['title'] as String,
                          style: AppTypography.headlineSmall.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.s),
                        if (error != null)
                          Text(
                            error,
                            style: AppTypography.bodySmall.copyWith(
                              color: colors.text.destructive,
                            ),
                          ),
                        for (final row in review['rows'] as List)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.xs,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  (row as Map)['label'] as String,
                                  style: AppTypography.bodyExtraSmall.copyWith(
                                    color: colors.text.secondary,
                                  ),
                                ),
                                Text(
                                  row['value'] as String,
                                  style: withTabularFigures(
                                    AppTypography.bodyMedium,
                                  ).copyWith(color: colors.text.primary),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Scanned ${review['request_bytes']} B',
                          style: AppTypography.bodyExtraSmall.copyWith(
                            color: colors.text.muted,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          _Fact('Bonsai public key', keystone['public_key'] as String),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  onPressed: review == null ? null : onReject,
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.medium,
                  child: const Text('Reject'),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: AppButton(
                  onPressed: review == null || error != null ? null : onConfirm,
                  size: AppButtonSize.medium,
                  child: const Text('Confirm'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A real Keystone or its simulator: the request's frames to scan with it, and
/// the camera for its reply.
class _QrKeystonePanel extends StatelessWidget {
  const _QrKeystonePanel({
    required this.keystone,
    required this.loading,
    required this.onScan,
    required this.onCancel,
  });

  final Map<String, dynamic> keystone;

  /// What the wallet is doing with a reply it has scanned, if anything.
  final String? loading;
  final VoidCallback? onScan;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final frames = (keystone['frames'] as List).cast<String>();
    final waiting = frames.isNotEmpty;
    return _Panel(
      title: 'Keystone',
      subtitle: 'Real device or simulator, over QR. Holds the seed.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: waiting
                ? Column(
                    children: [
                      Flexible(
                        child: KeystoneSigningQr(
                          phase: KeystonePcztQrStagePhase.ready,
                          urParts: frames,
                          error: null,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Scan this with the Keystone and confirm there, then scan its reply. ${frames.length} frames.',
                        textAlign: TextAlign.center,
                        style: AppTypography.bodySmall.copyWith(
                          color: colors.text.secondary,
                        ),
                      ),
                      Text(
                        'Reply scanned: ${keystone['progress']}%',
                        style: withTabularFigures(
                          AppTypography.bodySmall,
                        ).copyWith(color: colors.text.secondary),
                      ),
                    ],
                  )
                : loading != null
                ? _ReplyLoading(label: loading!)
                : Center(
                    child: Text(
                      'Waiting for a request.',
                      style: AppTypography.bodySmall.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: AppSpacing.s),
          _Fact('Bonsai public key', keystone['public_key'] as String? ?? '-'),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  onPressed: waiting ? onCancel : null,
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.medium,
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: AppButton(
                  onPressed: waiting ? onScan : null,
                  size: AppButtonSize.medium,
                  child: const Text('Scan reply'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Shown from the reply's last frame until the node has checked the transaction.
class _ReplyLoading extends StatelessWidget {
  const _ReplyLoading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox.square(
          dimension: 48,
          child: CircularProgressIndicator(strokeWidth: 4),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          'Reply scanned',
          style: AppTypography.headlineSmall.copyWith(
            color: colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '$label…',
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
      ],
    );
  }
}

/// How much of the Keystone's reply the camera has read, under its picture.
class _ScanProgress extends StatelessWidget {
  const _ScanProgress({required this.percent});

  final int percent;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$percent% scanned',
            style: withTabularFigures(
              AppTypography.headlineSmall,
            ).copyWith(color: colors.text.accent),
          ),
          const SizedBox(height: AppSpacing.xs),
          LinearProgressIndicator(value: percent / 100, minHeight: 6),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Keep the Keystone in view. This closes by itself when it has the whole reply.',
            style: AppTypography.bodySmall.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChainPanel extends StatelessWidget {
  const _ChainPanel({required this.chain});

  final Map<String, dynamic> chain;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hint = AppTypography.bodyExtraSmall.copyWith(
      color: colors.text.secondary,
    );
    final blocks = (chain['blocks'] as List).reversed.toList();
    return _Panel(
      title: 'Demo chain',
      subtitle: 'In-process node. Runs the real verifiers.',
      child: ListView(
        children: [
          _Fact('Height', '${chain['height']}'),
          _Fact('Nullifier set', '${chain['nullifiers']} nullifiers'),
          const SizedBox(height: AppSpacing.sm),
          _Title('Note commitment tree'),
          _Fact('Root', chain['root'] as String),
          for (final leaf in (chain['leaves'] as List).reversed)
            _LeafRow(leaf: leaf as Map<String, dynamic>),
          const SizedBox(height: AppSpacing.sm),
          _Title('Blocks'),
          for (final block in blocks)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${(block as Map)['height']}. ${block['label']}',
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.primary,
                    ),
                  ),
                  if (block['on_chain'] == null)
                    Text(
                      'Minted. Positions ${(block['positions'] as List).join(', ')}',
                      style: hint,
                    )
                  else
                    for (final fact in block['on_chain'] as List)
                      _Fact(
                        ((fact as List)[0] as String).replaceFirst(
                          'On chain: ',
                          '',
                        ),
                        fact[1] as String,
                      ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LeafRow extends StatelessWidget {
  const _LeafRow({required this.leaf});

  final Map<String, dynamic> leaf;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = AppTypography.codeSmall.copyWith(color: colors.text.primary);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
      child: Row(
        children: [
          SizedBox(width: 36, child: Text('${leaf['position']}', style: style)),
          Expanded(child: Text(leaf['commitment'] as String, style: style)),
          Text(
            leaf['owner'] as String,
            style: AppTypography.bodyExtraSmall.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _LogPanel extends StatelessWidget {
  const _LogPanel({required this.log});

  final List log;

  @override
  Widget build(BuildContext context) {
    final entries = log.reversed.toList();
    return _Panel(
      title: 'Step log',
      subtitle: 'Newest first. Timings, sizes, checks and chain data.',
      child: ListView.builder(
        itemCount: entries.length,
        itemBuilder: (context, i) =>
            _LogEntry(entry: entries[i] as Map<String, dynamic>),
      ),
    );
  }
}

class _LogEntry extends StatelessWidget {
  const _LogEntry({required this.entry});

  final Map<String, dynamic> entry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (label, color) = switch (entry['outcome']) {
      'ok' => ('ok', colors.text.success),
      'rejected' => ('node rejected', colors.text.destructive),
      'refused' => ('refused', colors.text.warning),
      'error' => ('error', colors.text.destructive),
      _ => ('', colors.text.secondary),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      padding: const EdgeInsets.all(AppSpacing.s),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.small),
        border: Border.all(
          color: entry['outcome'] == 'rejected' || entry['outcome'] == 'refused'
              ? color
              : colors.border.subtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${entry['step']} · ${entry['actor']}',
                  style: AppTypography.bodyExtraSmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ),
              Text(
                label,
                style: AppTypography.labelMedium.copyWith(color: color),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            entry['text'] as String,
            style: AppTypography.bodySmall.copyWith(color: colors.text.primary),
          ),
          for (final fact in entry['facts'] as List)
            _Fact((fact as List)[0] as String, fact[1] as String),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.base,
        borderRadius: BorderRadius.circular(AppRadii.medium),
        border: Border.all(color: colors.border.subtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: AppTypography.headlineSmall.copyWith(
              color: colors.text.accent,
            ),
          ),
          Text(
            subtitle,
            style: AppTypography.bodyExtraSmall.copyWith(
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
    child: Text(
      text,
      style: AppTypography.labelLarge.copyWith(
        color: context.colors.text.secondary,
      ),
    ),
  );
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _isPhone ? 120 : 200,
            child: Text(
              label,
              style: AppTypography.bodyExtraSmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: SelectableText(
              value,
              style: withTabularFigures(
                AppTypography.bodyExtraSmall,
              ).copyWith(color: colors.text.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _PartRow extends StatelessWidget {
  const _PartRow({required this.part});

  final Map<String, dynamic> part;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final real = part['real'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(
              real ? 'Real' : 'Stand-in',
              style: AppTypography.labelMedium.copyWith(
                color: real ? colors.text.success : colors.text.warning,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  part['name'] as String,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.primary,
                  ),
                ),
                Text(
                  part['detail'] as String,
                  style: AppTypography.bodySmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
