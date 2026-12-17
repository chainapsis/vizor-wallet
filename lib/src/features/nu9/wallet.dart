import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/config/network_config.dart';
import '../../rust/api/wallet.dart' as wallet;
import '../keystone/services/keystone_qr_config.dart';
import '../payment_links/models/vizor_payment_link.dart';
import 'flow.dart';

const _network = 'regtest';
// User-entered amounts for the automated regtest scenarios, in zatoshi.
const _giftAmount = 500000;
const _recurringAmount = 50000;

int _paymentAmount(Scenario scenario) => switch (scenario) {
  Scenario.full => 1000000,
  Scenario.contact => 220000,
  Scenario.diversified || Scenario.mixed => 100000,
  _ => throw StateError('No draft payment in this case.'),
};

void checkRegtest() {
  // Compile the recording ahead of time. JIT compilation of the first
  // desktop click can block the QR playback clock for several frames.
  const recording = kProfileMode && bool.fromEnvironment('VIZOR_NU9_RECORDING');
  if ((!kDebugMode && !recording) ||
      !Platform.isLinux ||
      kZcashDefaultNetworkName != _network ||
      !kPaymentLinkRegtestEnabled ||
      !Platform.environment.containsKey('VIZOR_NU9_SOCKET')) {
    throw StateError('Requires an isolated NU9 Linux regtest session.');
  }
}

/// One fresh SQLite database per participant. The worker gets no access to the
/// user's database, credential store or seed backups. Never print IPC messages.
class Nu9Wallet {
  Nu9Wallet._(this._root, this._worker)
    : _lines = StreamIterator(
        _worker.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );

  final Directory _root;
  final Process _worker;
  final StreamIterator<String> _lines;
  int _tip = 0;
  int _sequence = 0;
  late Evidence _last;
  late Evidence _short;
  late String _uri;
  late String _recipient;
  String? _backup;
  Directory? _restoreDb;
  Uri? _link;
  String? _claim;
  int? _claimAmount;
  bool _closed = false;
  final List<Evidence> _sent = [];

  static Future<Nu9Wallet> open() async {
    checkRegtest();
    final root = await Directory.systemTemp.createTemp('vizor-nu9-accounts-');
    final binary = File(
      Platform.resolvedExecutable,
    ).parent.uri.resolve('libexec/vizor-nu9');
    final process = await Process.start(binary.toFilePath(), ['wallet']);
    process.stderr.transform(utf8.decoder).listen(stderr.write);
    final client = Nu9Wallet._(root, process);
    try {
      await client._create(fund: true);
      return client;
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  Future<Evidence> _invoke(
    String op, {
    String? phrase,
    String? input,
    int? amount,
    int? fragmentLength,
  }) async {
    _worker.stdin.writeln(
      jsonEncode({
        'op': op,
        'phrase': ?phrase,
        'input': ?input,
        'amount': ?amount,
        'fragmentLength': ?fragmentLength,
      }),
    );
    await _worker.stdin.flush();
    if (!await _lines.moveNext().timeout(const Duration(minutes: 3))) {
      throw StateError('Regtest worker stopped in $op.');
    }
    final result = jsonDecode(_lines.current) as Evidence;
    _tip = result['tip'] as int;
    return result;
  }

  void _verify(Evidence state, String address) {
    if (!wallet.sameOrchardReceiver(
      network: _network,
      first: state['address'] as String,
      second: address,
    )) {
      throw StateError('NU9 and Vizor accounts disagree.');
    }
  }

  Future<Directory> _folder() =>
      Directory('${_root.path}/${_sequence++}').create();
  String _db(Directory folder) => '${folder.path}/zcash_wallet_regtest.db';

  Future<Evidence> _create({
    bool fund = false,
    bool backup = false,
    bool request = false,
  }) async {
    final folder = await _folder();
    final account = await wallet.createWallet(
      network: _network,
      dbPath: _db(folder),
      birthdayHeight: BigInt.from(fund ? 256 : _tip),
    );
    final data = await _invoke(
      fund ? 'fund' : 'create',
      phrase: account.mnemonic,
      fragmentLength: request ? keystoneQrFragmentLength : null,
    );
    _verify(data, account.unifiedAddress);
    if (backup) {
      _backup = account.mnemonic;
      _restoreDb = folder;
    }
    _uri = data['uri'] as String;
    _recipient = account.unifiedAddress;
    return data;
  }

  Future<Evidence> _restore() async {
    final backup = _backup!;
    final imported = await wallet.importWallet(
      mnemonic: backup,
      bip39Passphrase: '',
      network: _network,
      dbPath: _db(await _folder()),
      birthdayHeight: BigInt.from(256),
    );
    final result = await _invoke('restore', phrase: backup);
    _backup = null;
    _verify(result, imported.unifiedAddress);
    _verify(result, _recipient);
    if (result['uri'] != _uri) throw StateError('Restored request changed.');
    return result;
  }

  Future<Evidence> _fundLink() async {
    final gift = await wallet.generateSoftwareAccount(network: _network);
    await wallet.validateGiftAddress(
      mnemonic: gift.mnemonic,
      network: _network,
      address: gift.unifiedAddress,
    );
    final birthday = _tip;
    final result = await _invoke(
      'fundGift',
      phrase: gift.mnemonic,
      amount: _giftAmount,
    );
    _verify(result, gift.unifiedAddress);
    _link = VizorPaymentLink(
      network: _network,
      address: gift.unifiedAddress,
      amountZatoshi: BigInt.from(result['amount'] as int),
      mnemonic: gift.mnemonic,
      birthdayHeight: birthday,
      label: '',
      createdAt: DateTime.now().toUtc(),
    ).toShareUri();
    return result;
  }

  /// Never put the gift link in widget data or in the recorder's receipts.
  Future<void> copyGift() async {
    final link = _link ?? (throw StateError('No gift to share.'));
    await Clipboard.setData(ClipboardData(text: link.toString()));
  }

  Future<Evidence> _openLink() async {
    final text = await _pasted(_link!.toString());
    await Clipboard.setData(const ClipboardData(text: ''));
    final parsed = VizorPaymentLink.parse(text);
    _link = null;
    if (parsed.network != _network) {
      throw StateError('Unexpected gift network.');
    }
    final claimant = await wallet.importWallet(
      mnemonic: parsed.mnemonic,
      bip39Passphrase: '',
      network: _network,
      dbPath: _db(await _folder()),
      birthdayHeight: BigInt.from(parsed.birthdayHeight),
    );
    _claim = parsed.mnemonic;
    _claimAmount = parsed.amountZatoshi.toInt();
    final data = await _create();
    if (wallet.sameOrchardReceiver(
      network: _network,
      first: _recipient,
      second: claimant.unifiedAddress,
    )) {
      throw StateError('Claim wallet is not independent.');
    }
    final quote = await _invoke('quotePayment');
    return {...data, 'amount': _claimAmount, 'fee': quote['fee']};
  }

  Future<String> _pasted(String text) async {
    final pasted = await Clipboard.getData(Clipboard.kTextPlain);
    if (pasted?.text != text) {
      throw StateError('Incomplete clipboard transfer.');
    }
    return pasted!.text!;
  }

  Future<Evidence> _paste(String op, String text, Scenario scenario) async {
    final pasted = await _pasted(text);
    final result = await _invoke(op, input: pasted);
    return {
      ...result,
      'pasted': pasted,
      'recipient': op == 'pasteFull' ? _recipient : pasted,
      'amount': _paymentAmount(scenario),
    };
  }

  Future<Evidence> _mixedReview(Scenario scenario) async {
    await _create();
    final quote = await _invoke('quoteMixed');
    mixedFeePerOutput(quote);
    return {
      ...quote,
      'pq': _paymentAmount(scenario),
      'legacy': _paymentAmount(scenario) ~/ 2,
    };
  }

  Future<Evidence> _queueRegistration() =>
      _invoke('queue', phrase: wallet.generateMnemonic());

  /// The gift flow shows just one progress screen before the short code.
  /// Retain the intake proof and the traffic from both real operations.
  Future<Evidence> _giftRegistration() async {
    final intake = await _queueRegistration();
    final batch = await _invoke('batch');
    if (intake['digest'] is! String || batch['digest'] != intake['digest']) {
      throw StateError('Registration does not match the new wallet.');
    }
    return {
      ...batch,
      'bits': intake['bits'],
      for (final field in const [
        'relaySubmissions',
        'registryRequests',
        'registryHttp',
        'discoveryRequests',
        'overflowRequests',
      ])
        field: (intake[field] as int) + (batch[field] as int),
    };
  }

  Future<Evidence> perform(Scenario scenario, Stage stage) async {
    final current = switch (stage) {
      Stage.request => await _create(request: true),
      Stage.newKey => await _invoke('registrationOffer'),
      Stage.fork => await _create(),
      Stage.backup => await _create(backup: true),
      Stage.paste => await _paste('pasteFull', _uri, scenario),
      Stage.pay => {
        ...await _invoke('pay', amount: _last['amount'] as int),
        'recipient': _last['recipient'],
        'digest': _last['digest'],
        'addressLookups': _last['registryRequests'],
      },
      Stage.incoming => await _invoke('receiveFull'),
      Stage.sponsor => await _queueRegistration(),
      Stage.batch when scenario == Scenario.gift => await _giftRegistration(),
      Stage.batch => await _invoke('batch'),
      Stage.available => await _invoke('discoverable'),
      Stage.unlock => _short = await _invoke('unlock'),
      Stage.short => {..._short},
      Stage.lookingUp => {
        'tip': _tip,
        'recipient': await _pasted(_short['short'] as String),
      },
      Stage.lookup when scenario == Scenario.contact => {..._last},
      Stage.lookup || Stage.verified => await _paste(
        'pasteShort',
        _short['short'] as String,
        scenario,
      ),
      Stage.paidShort => await _invoke('receiveShort'),
      Stage.channel || Stage.secondReview || Stage.thirdReview => {
        ...await _invoke('quotePayment'),
        'recipient': _short['short'],
        'amount': _recurringAmount,
      },
      Stage.first ||
      Stage.second ||
      Stage.third => await _invoke('recurring', amount: _last['amount'] as int),
      Stage.synced => await _invoke('syncChannel'),
      Stage.diversify => await _invoke('diversify'),
      Stage.registerReview => {..._last},
      Stage.register => await _invoke('registerSelf'),
      Stage.payFresh => {
        ...await _invoke('payDiversified', amount: _last['amount'] as int),
        'recipient': _last['recipient'],
        'digest': _last['digest'],
        'addressLookups': _last['registryRequests'],
      },
      Stage.receivedFresh => await _invoke('receiveDiversified'),
      Stage.giftDraft => await _invoke('quoteGift', amount: _giftAmount),
      Stage.gift => await _fundLink(),
      Stage.open => await _openLink(),
      Stage.sweep => await _invoke(
        'sweep',
        phrase: _claim!,
        amount: _claimAmount!,
      ),
      Stage.claimed => await _invoke('receiveSweep'),
      Stage.wipe => await _wipe(),
      Stage.offline => await _invoke('offline', input: _uri, amount: 90000),
      Stage.burst => await _invoke('burst', input: _uri, amount: 25000),
      Stage.restoring => {'tip': _tip},
      Stage.restore => await _restore(),
      Stage.history => {..._last},
      Stage.separate => await _invoke('partition', amount: 180000),
      Stage.rejoin => await _invoke('rejoin', amount: 260000),
      Stage.retry => {...await _invoke('retry'), 'pending': _last['pending']},
      Stage.stale => await _invoke('stale'),
      Stage.wrongKey => await _invoke('wrongKey'),
      Stage.badHint => await _invoke('badHint'),
      Stage.downgrade => await _invoke('downgrade'),
      Stage.quote => await _mixedReview(scenario),
      Stage.sendMixed => await _invoke(
        'mixed',
        phrase: wallet.generateMnemonic(),
        amount: _last['pq'] as int,
      ),
      Stage.receivedMixed => await _invoke('receiveMixed'),
    };
    if (stage.isRecurringResult ||
        stage == Stage.pay ||
        stage == Stage.payFresh ||
        stage == Stage.gift ||
        stage == Stage.sendMixed) {
      final expected = stage == Stage.sendMixed
          ? (_last['pq'] as int) + (_last['legacy'] as int)
          : _last['amount'];
      if (current['amount'] != expected || current['fee'] != _last['fee']) {
        throw StateError('Receipt does not match approved payment.');
      }
    }
    if (stage.isRecurringResult) {
      _sent.add({'amount': current['amount'], 'txid': current['txid']});
      current['history'] = List<Evidence>.of(_sent);
    }
    if (stage == Stage.register && current['fee'] != _last['fee']) {
      throw StateError('Registration fee changed.');
    }
    if (stage == Stage.sweep) {
      _claim = null;
      if (current['fee'] != _last['fee'] ||
          (current['amount'] as int) + (current['fee'] as int) !=
              _claimAmount) {
        throw StateError('Redemption differs from the review.');
      }
    }
    if (stage == Stage.claimed) {
      current['fee'] = _last['fee'];
      current['card'] = _claimAmount;
    }
    if (stage == scenario.steps.last) {
      final agree = await _invoke('agree');
      if (agree['height'] != current['tip']) {
        throw StateError('Node height mismatch.');
      }
      current['tipHash'] = agree['hash'];
    }
    _last = current;
    return current;
  }

  Future<Evidence> _wipe() async {
    checkRegtest();
    final folder = _restoreDb!;
    if (folder.parent.path != _root.path || !await File(_db(folder)).exists()) {
      throw StateError('Missing disposable recovery database.');
    }
    await folder.delete(recursive: true);
    if (await folder.exists()) {
      throw StateError('Failed to remove disposable wallet.');
    }
    _restoreDb = null;
    final result = await _invoke('wipe');
    if (result['erased'] != true || result['digest'] != _last['digest']) {
      throw StateError('Regtest wallet was not cleared.');
    }
    return result;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _worker.stdin.close();
      await _lines.cancel();
      final status = await _worker.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          _worker.kill(ProcessSignal.sigkill);
          return _worker.exitCode;
        },
      );
      if (status != 0) {
        throw StateError('NU9 wallet worker exited with $status.');
      }
    } finally {
      if (await _root.exists()) await _root.delete(recursive: true);
    }
  }
}
