// l10n-ignore-file: developer-only Regtest demo.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../rust/api/hw_demo.dart';

typedef RecoveryAction = Future<String> Function({required String action});

class SoftwareRecoveryScreen extends StatefulWidget {
  const SoftwareRecoveryScreen({
    super.key,
    required this.port,
    this.run = hwDemoRun,
  });

  final int port;
  final RecoveryAction run;

  @override
  State<SoftwareRecoveryScreen> createState() => _SoftwareRecoveryScreenState();
}

class _SoftwareRecoveryScreenState extends State<SoftwareRecoveryScreen> {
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
          : 'Proving and submitting $pool recovery';
      _error = null;
    });
    try {
      final action = pool == null ? 'scan' : '$pool:${_snapshot!['anchor']}';
      final result =
          jsonDecode(
                await widget.run(action: 'recovery:${widget.port}:$action'),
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

  Future<void> _review(Map<String, dynamic> row) async {
    final pool = row['pool'] as String;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Recover from $pool?'),
        content: Text(
          'Send ${row['value'] - row['fee']} zatoshis to the demo recipient in Ironwood. '
          'The fee is ${row['fee']} zatoshis. This uses public Regtest funds.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          AppButton(
            key: const ValueKey('recovery-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Confirm recovery'),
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
                  Text('Software recovery', style: AppTypography.headlineSmall),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'Local Regtest  •  Ztreamer on port ${widget.port}  •  '
                    'Block ${_snapshot?['height'] ?? '…'}',
                  ),
                  const SizedBox(height: AppSpacing.md),
                  const Text(
                    'Move the two original notes from each pool to the Ironwood demo recipient. All amounts are in zatoshis.',
                  ),
                  for (final row in _rows) _poolCard(row),
                  if (_busy != null) ...[
                    const LinearProgressIndicator(),
                    Text('$_busy…'),
                  ],
                  if (_error != null)
                    Text(_error!, key: const ValueKey('recovery-error')),
                  if (_pending)
                    const Text(
                      'Check for confirmation before starting another recovery.',
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: AppButton(
                      key: const ValueKey('recovery-refresh'),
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
                  child: Text(
                    '$pool → Ironwood',
                    style: AppTypography.bodyMediumStrong,
                  ),
                ),
                if (receipt == null)
                  AppButton(
                    key: ValueKey('recover-$pool'),
                    onPressed: _busy == null && _error == null && !_pending
                        ? () => _review(row)
                        : null,
                    child: const Text('Recover'),
                  )
                else
                  Text(
                    receipt['status'] as String,
                    key: ValueKey('status-$pool'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${row['notes']} notes · ${row['value']}     Fee ${row['fee']}     '
              'Recipient gets ${row['value'] - row['fee']}',
            ),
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
