// l10n-ignore-file: developer-only Regtest demo.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../rust/api/hw_demo.dart';

typedef PqShieldedAction = Future<String> Function({required String action});

class PqShieldedScreen extends StatefulWidget {
  const PqShieldedScreen({super.key, required this.port, this.run = hwDemoRun});

  final int port;
  final PqShieldedAction run;

  @override
  State<PqShieldedScreen> createState() => _PqShieldedScreenState();
}

class _PqShieldedScreenState extends State<PqShieldedScreen> {
  Map<String, dynamic>? _snapshot;
  String? _busy;
  String? _error;

  @override
  void initState() {
    super.initState();
    _request();
  }

  Future<void> _request([String? pool]) async {
    if (_busy != null) return;
    setState(() {
      _busy = pool == null
          ? 'Scanning Regtest'
          : 'Proving and submitting the $pool transaction';
      _error = null;
    });
    try {
      final action = pool == null ? 'scan' : '$pool:${_snapshot!['anchor']}';
      final result =
          jsonDecode(
                await widget.run(action: 'pq-shielded:${widget.port}:$action'),
              )
              as Map<String, dynamic>;
      if (!mounted) return;
      if (pool == null) {
        _snapshot = result;
      } else {
        _rows.singleWhere((row) => row['pool'] == pool)['receipt'] = result;
      }
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Iterable<Map<String, dynamic>> get _rows =>
      (_snapshot?['rows'] as List? ?? []).cast<Map<String, dynamic>>();

  bool get _pending => _rows.any(
    (row) => ['Submitted', 'Unknown'].contains(row['receipt']?['status']),
  );

  String _destination(String pool) =>
      (pool == 'Sapling' || pool == 'Unshield') ? 'PQ transparent' : 'Ironwood';

  Future<void> _review(Map<String, dynamic> row) async {
    final pool = row['pool'] as String;
    final net = row['value'] - row['fee'];
    final details = switch (pool) {
      'Shield' =>
        'Spend the public input of ${row["public"]} zatoshis. The demo recipient gets $net zatoshis in two Ironwood notes.',
      'Unshield' =>
        'Send ${row["public"]} zatoshis to the demo PQ transparent receiver. The amount and receiver commitment will be public. Return ${net - row["public"]} zatoshis to Ironwood.',
      'Sapling' =>
        'Send $net zatoshis to the demo recipient in PQ transparent. The amount and receiver commitment will be public.',
      _ =>
        'Send $net zatoshis to the demo recipient in Ironwood. This key switch creates two Ironwood notes.',
    };
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(switch (pool) {
          'Sapling' => 'Withdraw from Sapling?',
          'Shield' => 'Shield the PQ transparent coin?',
          'Unshield' => 'Unshield Ironwood notes?',
          _ => 'Switch $pool keys?',
        }),
        content: Text(
          '$details The fee is ${row["fee"]} zatoshis. This uses public Regtest funds.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          AppButton(
            key: const ValueKey('pq-shielded-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Confirm transaction'),
          ),
        ],
      ),
    );
    if (mounted && approved == true) await _request(pool);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'PQ shielded transfers',
                    style: AppTypography.headlineSmall,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'Local Regtest  •  Ztreamer on port ${widget.port}  •  '
                    'Block ${_snapshot?['height'] ?? '…'}',
                  ),
                  const SizedBox(height: AppSpacing.md),
                  const Text(
                    'Withdraw Sapling to a PQ transparent address. Switch Orchard and Ironwood notes to a new Ironwood key. Then shield the withdrawn coin and unshield part of the new notes. All amounts are in zatoshis.',
                  ),
                  for (final row in _rows) _poolCard(row),
                  if (_busy != null) ...[
                    const LinearProgressIndicator(),
                    Text('$_busy…'),
                  ],
                  if (_error != null)
                    Text(_error!, key: const ValueKey('pq-shielded-error')),
                  if (_pending)
                    const Text(
                      'Check for confirmation before starting another transaction.',
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: AppButton(
                      key: const ValueKey('pq-shielded-refresh'),
                      variant: AppButtonVariant.secondary,
                      onPressed: _busy == null ? () => _request() : null,
                      child: const Text('Refresh'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _poolCard(Map<String, dynamic> row) {
    final pool = row['pool'] as String;
    final receipt = row['receipt'] as Map<String, dynamic>?;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(switch (pool) {
                    'Shield' => 'PQ transparent → Ironwood',
                    'Unshield' => 'Ironwood → PQ transparent',
                    _ => '$pool → ${_destination(pool)}',
                  }, style: AppTypography.bodyMediumStrong),
                ),
                if (receipt == null)
                  AppButton(
                    key: ValueKey('transfer-$pool'),
                    onPressed: _busy == null && _error == null && !_pending
                        ? () => _review(row)
                        : null,
                    child: Text(switch (pool) {
                      'Sapling' => 'Withdraw',
                      'Shield' || 'Unshield' => pool,
                      _ => 'Switch keys',
                    }),
                  )
                else
                  Text(
                    receipt['status'] as String,
                    key: ValueKey('status-$pool'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(switch (pool) {
              'Shield' =>
                '1 coin · ${row["value"]}     Fee ${row["fee"]}     Shield ${row["value"] - row["fee"]}',
              'Unshield' =>
                '2 notes · ${row["value"]}     Fee ${row["fee"]}     Public ${row["public"]}     Ironwood ${row["value"] - row["fee"] - row["public"]}',
              _ =>
                '${row["notes"]} notes · ${row["value"]}     Fee ${row["fee"]}     Recipient gets ${row["value"] - row["fee"]}',
            }),
            if (receipt != null) ...[
              Text(
                receipt['id'] as String,
                key: ValueKey('txid-$pool'),
                style: AppTypography.bodySmall,
              ),
              if (receipt['status'] == 'Unknown')
                const Text(
                  'Submission could not be confirmed. Refresh to check for a mined transaction.',
                ),
              if (receipt['status'] == 'Rejected')
                const Text(
                  'Ztreamer rejected this transaction. Restart with a fresh Regtest chain.',
                ),
            ],
          ],
        ),
      ),
    );
  }
}
