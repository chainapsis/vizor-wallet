import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/wallet_paths.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../rust/api/wallet.dart' as native;

final hybridDbPathProvider = Provider<Future<String> Function()>(
  (_) => getWalletDbPath,
);

bool _enabled(WidgetRef ref) =>
    const bool.fromEnvironment('VIZOR_HYBRID_REGTEST') &&
    Platform.isMacOS &&
    ref.watch(rpcEndpointProvider).networkName == 'regtest' &&
    ref.watch(appSecurityProvider).isUnlocked;

class HybridRegtestButton extends ConsumerWidget {
  const HybridRegtestButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_enabled(ref)) return const SizedBox.shrink();
    final account = ref.watch(accountProvider).value?.activeAccount;
    final index = account?.zip32AccountIndex;
    if (account == null || account.isHardware || index == null) {
      return const SizedBox.shrink();
    }
    return TextButton(
      onPressed: () => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _Panel(account.uuid, index),
      ),
      child: const Text('Ironwood • ML-KEM-1024 localnet'),
    );
  }
}

BigInt? hybridAmount(String input) {
  final parts = RegExp(r'^(\d{1,8})(?:\.(\d{1,8}))?$').firstMatch(input.trim());
  if (parts == null) return null;
  final value = BigInt.parse(parts[1]! + (parts[2] ?? '').padRight(8, '0'));
  return value > BigInt.zero && value <= BigInt.from(2100000000000000)
      ? value
      : null;
}

String _zec(BigInt amount) {
  final digits = amount.toString().padLeft(9, '0');
  return '${digits.substring(0, digits.length - 8)}.${digits.substring(digits.length - 8)} ZEC';
}

class _Panel extends ConsumerStatefulWidget {
  const _Panel(this.uuid, this.index);
  final String uuid;
  final int index;
  @override
  ConsumerState<_Panel> createState() => _PanelState();
}

class _PanelState extends ConsumerState<_Panel> {
  final to = TextEditingController(),
      amount = TextEditingController(),
      memo = TextEditingController();
  native.HybridWalletResult? result;
  bool busy = false, review = false;
  String? error, pending;
  @override
  void dispose() {
    to.dispose();
    amount.dispose();
    memo.dispose();
    super.dispose();
  }

  bool get valid =>
      ref.read(appSecurityProvider).isUnlocked &&
      ref.read(accountProvider).value?.activeAccountUuid == widget.uuid &&
      ref.read(rpcEndpointProvider).networkName == 'regtest';

  Future<void> run({
    bool offline = false,
    bool send = false,
    bool validate = false,
  }) async {
    if (busy || !valid) return;
    final value = hybridAmount(amount.text);
    if (send && (pending != null || !review || value == null)) return;
    setState(() {
      busy = true;
      error = null;
      review = false;
    });
    try {
      final path = await ref.read(hybridDbPathProvider)();
      if (!mounted || !valid) return;
      final data = await native.regtestHybridWallet(
        dbPath: path,
        network: 'regtest',
        accountUuid: widget.uuid,
        accountIndex: widget.index,
        password: ref
            .read(appSecurityProvider.notifier)
            .requireSessionPasswordForNativeSecretUse(),
        receiverOnly: offline || validate,
        destination: send || validate ? to.text.trim() : null,
        amountZats: send ? value! : BigInt.zero,
        memo: send ? memo.text : '',
      );
      if (!mounted || !valid) return;
      setState(() {
        if (validate) {
          review = true;
          return;
        }
        if (data.txid != null) {
          pending = data.txid;
          amount.clear();
          to.clear();
          memo.clear();
        } else if (!offline && result?.balanceZats != data.balanceZats) {
          pending = null;
        }
        result = data;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => error = validate
              ? "Check your receiver, network and unlocked account."
              : send
              ? 'Submission unconfirmed. Check the receiver and refresh before retrying.'
              : 'Unable to load this account. Check the local build and node.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void preview() {
    final value = hybridAmount(amount.text);
    setState(() {
      if (value == null || value + BigInt.from(50000) > result!.balanceZats!) {
        error =
            'Enter a positive amount with up to eight decimals and leave 0.0005 ZEC for the fee.';
      } else if (!to.text.trim().startsWith('iwregtest1mlkem1024v1.') ||
          utf8.encode(memo.text).length > 512) {
        error =
            'Paste a hybrid Regtest receiver and use up to 512 bytes for the memo.';
      } else {
        error = null;
      }
    });
    if (error == null) run(validate: true);
  }

  @override
  Widget build(BuildContext context) {
    final ok =
        _enabled(ref) &&
        ref.watch(accountProvider).value?.activeAccountUuid == widget.uuid;
    final balance = result?.balanceZats;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: const Text('Ironwood localnet'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!ok)
                  const Text('Account unavailable. Close this panel.')
                else ...[
                  const Text('Regtest only • ML-KEM-1024 • 127.0.0.1:48239'),
                  if (busy) const LinearProgressIndicator(),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (!review) ...[
                    Wrap(
                      children: [
                        if (result == null)
                          TextButton(
                            onPressed: busy ? null : () => run(offline: true),
                            child: const Text('Show receiver'),
                          ),
                        if (result != null)
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => Clipboard.setData(
                                    ClipboardData(text: result!.receiver),
                                  ),
                            child: const Text('Copy full receiver'),
                          ),
                        TextButton(
                          onPressed: busy ? null : () => run(),
                          child: const Text('Refresh from genesis'),
                        ),
                      ],
                    ),
                    if (result != null)
                      SelectableText(result!.receiver, maxLines: 3),
                    if (pending != null)
                      SelectableText(
                        'Submitted • refresh after mining\n$pending',
                      ),
                    if (balance != null) ...[
                      Text(
                        'Confirmed  ${_zec(balance)}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      for (final m in result!.memos)
                        if (m.isNotEmpty) Text('Memo • $m'),
                    ],
                  ],
                  if (balance != null && pending == null) ...[
                    TextField(
                      controller: to,
                      readOnly: review || busy,
                      maxLines: review ? null : 3,
                      decoration: const InputDecoration(
                        labelText: 'Paste receiver',
                      ),
                    ),
                    TextField(
                      controller: amount,
                      readOnly: review || busy,
                      decoration: const InputDecoration(
                        labelText: 'Amount in ZEC',
                      ),
                    ),
                    TextField(
                      controller: memo,
                      readOnly: review || busy,
                      decoration: const InputDecoration(labelText: 'Memo'),
                    ),
                    const Text(
                      'Fee 0.0005 ZEC • requires one confirmed note covering the total',
                    ),
                    if (review)
                      Text(
                        'Total ${_zec(hybridAmount(amount.text)! + BigInt.from(50000))}',
                      ),
                  ],
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (ok && review)
            TextButton(
              onPressed: () => setState(() => review = false),
              child: const Text('Edit'),
            ),
          if (ok && balance != null && pending == null)
            FilledButton(
              onPressed: busy
                  ? null
                  : review
                  ? () => run(send: true)
                  : preview,
              child: Text(review ? 'Confirm and send' : 'Review payment'),
            ),
        ],
      ),
    );
  }
}
