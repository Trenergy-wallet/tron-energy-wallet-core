import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:blockchain_utils/blockchain_utils.dart'
    hide Either, Left, Right;
import 'package:test/test.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

import 'utxo_fakes.dart';

/// m/84'/2'/0'/0/0 of [testMnemonic]: matches the blockchain_utils BIP-84
/// Litecoin encoder and the default P2WPKH path of the reference wallet
const _ltcMainnetAddress = 'ltc1qjmxnz78nmc8nq77wuxh25n2es7rzm5c2rkk4wh';
const _ltcTestnetAddress = 'tltc1qjmxnz78nmc8nq77wuxh25n2es7rzm5c25y4uaa';

/// m/84'/0'/0'/0/0 of [testMnemonic] (BIP-84 test vector)
const _btcSegwitAddress = 'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu';

const LitecoinNetwork _network = LitecoinNetwork.mainnet;

final String _utxoTxId = 'aa' * 32;

TransactionsServiceLTCImpl _service({
  LitecoinNetwork network = _network,
  String mnemonic = testMnemonic,
  BTCNodeRepo? nodeRepo,
  Fees fees = testFees,
  AppExceptionWithCode? estimateFeeError,
  List<String>? estimateAmounts,
}) => TransactionsServiceLTCImpl(
  network: network,
  btcNodeRepo: nodeRepo ?? FakeNodeRepo(confirmed: [utxo(_utxoTxId)]),
  getSigningKey: (_) async => mnemonic,
  estimateFee: testEstimateFee(
    fees: fees,
    error: estimateFeeError,
    amounts: estimateAmounts,
  ),
);

String _recipient([BasedUtxoNetwork network = _network]) =>
    otherSegwit(network);

TransferParamsBTC _params({
  String? to,
  String from = _ltcMainnetAddress,
  String amount = '0.001',
  AppBlockchain appBlockchain = AppBlockchain.litecoin,
  TokenWalletType tokenWalletType = TokenWalletType.master,
  String? message,
  EstimateFeeModel? userApprovedFee,
  String? txIdToPumpFeeBTC,
}) => TransferParamsBTC(
  to: to ?? _recipient(),
  from: from,
  amount: BigRational.parseDecimal(amount),
  tokenWalletType: tokenWalletType,
  feeType: FeeType.optimal,
  message: message,
  userApprovedFee: userApprovedFee,
  txIdToPumpFeeBTC: txIdToPumpFeeBTC,
  appBlockchain: appBlockchain,
);

void main() {
  group('TransactionsServiceLTCImpl.initializeWalletAndGetInfo', () {
    test('mainnet: native SegWit address', () async {
      final service = _service();
      expect(service.appBlockchain, AppBlockchain.litecoin);
      final info = await service.initializeWalletAndGetInfo(masterKey: '');
      expect(info.address, _ltcMainnetAddress);
    });

    test('testnet: native SegWit address', () async {
      final info = await _service(
        network: LitecoinNetwork.testnet,
      ).initializeWalletAndGetInfo(masterKey: '');
      expect(info.address, _ltcTestnetAddress);
    });

    test('THROWS unableToDecodeWallet when master key is null', () {
      expect(
        _service().initializeWalletAndGetInfo(),
        throwsCode(ExceptionCode.unableToDecodeWallet),
      );
    });

    test('THROWS unableToRetrieveMnemonic when mnemonic is empty', () {
      expect(
        _service(mnemonic: '').initializeWalletAndGetInfo(masterKey: ''),
        throwsCode(ExceptionCode.unableToRetrieveMnemonic),
      );
    });
  });

  test('TransactionsServiceLTCImpl.spenderAddress: native SegWit', () {
    final publicKey = ECPrivate.fromBytes(List.filled(32, 1)).getPublic();
    expect(_service().spenderAddress(publicKey), isA<P2wpkhAddress>());
  });

  group('TransactionsServiceLTCImpl.createTransaction', () {
    test('builds and signs P2WPKH transaction with change', () async {
      final service = _service();
      final params = _params();
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: params,
        masterKey: '',
      );
      final tx = decodeTx(
        await service.createTransaction(params: params, masterKey: ''),
      );

      expect(tx.inputs.single.txId, _utxoTxId);
      // No RBF signal: Litecoin can't replace anyway
      expect(tx.inputs.single.sequence, BitcoinOpCodeConst.defaultTxSequence);
      // P2WPKH witness: signature + public key (Taproot would have one item)
      final witness = tx.witnesses.single.stack;
      expect(witness, hasLength(2));
      final publicKey = ECPublic.fromHex(witness[1]);
      expect(
        publicKey.toSegwitAddress().toAddress(_network),
        _ltcMainnetAddress,
      );
      // BIP-143 digest of the input: signature must be valid, not just present
      final digest = tx.getTransactionSegwitDigit(
        txInIndex: 0,
        script: publicKey.toAddress().toScriptPubKey(),
        amount: BigInt.from(1000000),
      );
      final signature = BytesUtils.fromHexString(witness[0]);
      expect(
        publicKey.verifyDerSignature(
          digest: digest,
          // Last byte is the sighash type
          signature: signature.sublist(0, signature.length - 1),
        ),
        isTrue,
      );

      final sent = sentTo(tx, _recipient(), _network);
      expect(sent, BigInt.from(100000));
      final change = sentTo(tx, _ltcMainnetAddress, _network);
      final fee = BigInt.from(1000000) - sent - change;
      // optimal = halfHourFee = 10 sat/vB
      expect(fee, BigInt.from(10 * prepared.transactionVSize));
      expect(prepared.replacedTransactions, isEmpty);
      expect(prepared.maxRbfTransactionFeeRatePer1B, 0);
    });

    test('passes the amount to 2.4 as decimal text', () async {
      final amounts = <String>[];
      await _service(estimateAmounts: amounts).createTransaction(
        params: _params(amount: '0.0000001'),
        masterKey: '',
      );
      // A double would be written as 1e-7
      expect(amounts, ['0.0000001']);
    });

    test('adds OP_RETURN output for message', () async {
      final tx = decodeTx(
        await _service().createTransaction(
          params: _params(message: 'hello'),
          masterKey: '',
        ),
      );
      expect(tx.outputs, hasLength(3));
      expect(tx.outputs.where((o) => o.amount == BigInt.zero), hasLength(1));
    });

    // Recipient addresses are encoded here from the Litecoin Core version
    // bytes (chainparams.cpp) and the expected scripts are written by hand,
    // so the check does not depend on bitcoin_base address encoding
    final hash20 = List<int>.filled(20, 7);
    final hash20Hex = BytesUtils.toHexString(hash20);
    final hash32 = List<int>.filled(32, 7);
    final recipients =
        <String, ({LitecoinNetwork network, String to, String script})>{
          'legacy P2PKH (L...)': (
            network: LitecoinNetwork.mainnet,
            to: Base58Encoder.checkEncode([48, ...hash20]),
            script: '76a914${hash20Hex}88ac',
          ),
          'P2SH (M...)': (
            network: LitecoinNetwork.mainnet,
            to: Base58Encoder.checkEncode([50, ...hash20]),
            script: 'a914${hash20Hex}87',
          ),
          'P2WSH (ltc1q..., 32 bytes)': (
            network: LitecoinNetwork.mainnet,
            to: SegwitBech32Encoder.encode('ltc', 0, hash32),
            script: '0020${BytesUtils.toHexString(hash32)}',
          ),
          'testnet legacy P2PKH (m.../n...)': (
            network: LitecoinNetwork.testnet,
            to: Base58Encoder.checkEncode([111, ...hash20]),
            script: '76a914${hash20Hex}88ac',
          ),
          'testnet P2SH (Q...)': (
            network: LitecoinNetwork.testnet,
            to: Base58Encoder.checkEncode([58, ...hash20]),
            script: 'a914${hash20Hex}87',
          ),
        };
    for (final MapEntry(key: type, value: recipient) in recipients.entries) {
      test('builds transaction to $type recipient', () async {
        final isMainnet = recipient.network == LitecoinNetwork.mainnet;
        final tx = decodeTx(
          await _service(network: recipient.network).createTransaction(
            params: _params(
              to: recipient.to,
              from: isMainnet ? _ltcMainnetAddress : _ltcTestnetAddress,
            ),
            masterKey: '',
          ),
        );
        final sent = tx.outputs.where(
          (o) => o.scriptPubKey.toHex() == recipient.script,
        );
        expect(sent.single.amount, BigInt.from(100000));
      });
    }

    test('THROWS unableToCreateTransaction for deprecated P2SH (3...)', () {
      // Old P2SH version byte 5 (same as Bitcoin): bitcoin_base accepts only
      // the current one (50, M...), the same hash must be sent as M...
      expect(
        _service().createTransaction(
          params: _params(to: Base58Encoder.checkEncode([5, ...hash20])),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.unableToCreateTransaction),
      );
    });

    test('THROWS AppIncorrectBlockchainException for bitcoin params', () {
      expect(
        _service().createTransaction(
          params: _params(appBlockchain: AppBlockchain.bitcoin),
          masterKey: '',
        ),
        throwsA(isA<AppIncorrectBlockchainException>()),
      );
    });

    test('THROWS amountIsNotPositive for zero amount', () {
      expect(
        _service().createTransaction(
          params: _params(amount: '0'),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.amountIsNotPositive),
      );
    });

    test('THROWS unableToCreateTransaction for bitcoin recipient', () {
      expect(
        _service().createTransaction(
          params: _params(to: _btcSegwitAddress),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.unableToCreateTransaction),
      );
    });

    test('THROWS unableToCreateTransaction for Taproot recipient', () {
      // bitcoin_base does not support Taproot for Litecoin
      final ltcTaproot = SegwitBech32Encoder.encode(
        'ltc',
        1,
        List.filled(32, 1),
      );
      expect(
        _service().createTransaction(
          params: _params(to: ltcTaproot),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.unableToCreateTransaction),
      );
    });

    for (final txId in ['', 'cc' * 32]) {
      test('THROWS unableToCreateTransaction to bump fee "$txId"', () {
        expect(
          _service().createTransaction(
            params: _params(txIdToPumpFeeBTC: txId),
            masterKey: '',
          ),
          throwsCode(ExceptionCode.unableToCreateTransaction, 'not supported'),
        );
      });
    }

    test('THROWS unableToCreateTransaction when the fee is below economy', () {
      // optimal = halfHourFee
      expect(
        _service(
          fees: const Fees(fastestFee: 20, halfHourFee: 3, economyFee: 5),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(ExceptionCode.unableToCreateTransaction, 'Fee is too low'),
      );
    });

    test('THROWS unableToDecodeWallet when from is not the wallet', () {
      expect(
        _service().createTransaction(
          params: _params(from: _recipient()),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.unableToDecodeWallet),
      );
    });

    test('THROWS tokenIsNotSupported for non master token', () {
      expect(
        _service().createTransaction(
          params: _params(tokenWalletType: TokenWalletType.child),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.tokenIsNotSupported),
      );
    });

    test('THROWS estimateFee error as is', () {
      final error = AppException(code: ExceptionCode.backendGeneralError);
      expect(
        _service(
          estimateFeeError: error,
        ).createTransaction(params: _params(), masterKey: ''),
        throwsA(same(error)),
      );
    });

    test('THROWS amountIsNotPositive without UTXO', () {
      expect(
        _service(
          nodeRepo: FakeNodeRepo(),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(ExceptionCode.amountIsNotPositive),
      );
    });

    test('THROWS amountIsNotPositive when balance does not cover fee', () {
      expect(
        _service().createTransaction(
          params: _params(amount: '0.01'),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.amountIsNotPositive),
      );
    });

    test('THROWS amountIsNotPositive for invalid fees', () {
      expect(
        _service(
          fees: Fees.invalid,
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(ExceptionCode.amountIsNotPositive),
      );
    });

    test('THROWS AppFeeChangedException when fee grew after approve', () {
      expect(
        _service().createTransaction(
          params: _params(
            userApprovedFee: testEstimate(
              const Fees(fastestFee: 20, halfHourFee: 9, economyFee: 5),
            ),
          ),
          masterKey: '',
        ),
        throwsA(isA<AppFeeChangedException>()),
      );
    });
  });

  group('TransactionsServiceLTCImpl: pending transactions', () {
    final spentTxId = '17' * 32;
    final ownPendingTxId = '9e' * 32;
    final foreignPendingTxId = 'f0' * 32;

    /// The case of the log: the confirmed output is spent by our pending
    /// transaction, v2 still returns it, v1 returns its change instead
    TransactionBtcNode ownPending({int confirmations = 0}) => pendingTx(
      ownPendingTxId,
      from: _ltcMainnetAddress,
      inputs: [(txId: spentTxId, vout: 1)],
      outputs: [
        (address: _recipient(), value: 100000),
        (address: _ltcMainnetAddress, value: 3183700),
      ],
      confirmations: confirmations,
    );

    final foreignPending = pendingTx(
      foreignPendingTxId,
      from: otherSegwit(_network, 3),
      inputs: [(txId: 'ee' * 32, vout: 0)],
      outputs: [(address: _ltcMainnetAddress, value: 500000)],
      rbf: false,
    );

    final spent = utxo(spentTxId, vout: 1, value: 3284405);
    final ownChange = utxo(
      ownPendingTxId,
      vout: 1,
      value: 3183700,
      confirmations: 0,
    );
    final incoming = utxo(foreignPendingTxId, value: 500000, confirmations: 0);

    test('spends own unconfirmed change, not the spent output', () async {
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [spent],
          withMempool: [ownChange],
          txs: {ownPendingTxId: ownPending()},
        ),
      );
      final params = _params(amount: '0.002');
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: params,
        masterKey: '',
      );
      expect(prepared.sumOfUtxo, BigInt.from(3183700));
      expect(prepared.replacedTransactions, isEmpty);
      expect(prepared.maxRbfTransactionFeeRatePer1B, 0);

      final tx = decodeTx(
        await service.createTransaction(params: params, masterKey: ''),
      );
      expect(tx.inputs.single.txId, ownPendingTxId);
      expect(tx.inputs.single.txIndex, 1);
      // Outputs of the pending transaction are not carried over
      expect(sentTo(tx, _recipient(), _network), BigInt.from(200000));
      final change = sentTo(tx, _ltcMainnetAddress, _network);
      final fee = BigInt.from(3183700 - 200000) - change;
      // Only the own fee rate: nothing to outbid
      expect(fee, BigInt.from(10 * prepared.transactionVSize));
    });

    test('keeps confirmed outputs not spent by pending ones', () async {
      final other = utxo('cd' * 32, value: 400000);
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [spent, other],
          withMempool: [other, ownChange],
          txs: {ownPendingTxId: ownPending()},
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.sumOfUtxo, BigInt.from(400000 + 3183700));
      expect(
        prepared.accountsUtxos.map((e) => e.utxo.txHash),
        unorderedEquals([other.txid, ownPendingTxId]),
      );
    });

    test('does not spend unconfirmed outputs of a foreign one', () async {
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [utxo(_utxoTxId)],
          withMempool: [utxo(_utxoTxId), incoming],
          txs: {foreignPendingTxId: foreignPending},
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.accountsUtxos.single.utxo.txHash, _utxoTxId);
    });

    // Log of 1196: on a new block /tx sees the confirmation, the list does
    // not yet
    test('spends own one the node already shows confirmed', () async {
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [spent],
          withMempool: [ownChange],
          txs: {ownPendingTxId: ownPending(confirmations: 1)},
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.sumOfUtxo, BigInt.from(3183700));
      expect(prepared.accountsUtxos.single.utxo.txHash, ownPendingTxId);
    });

    test('spends foreign one the node already shows confirmed', () async {
      final service = _service(
        nodeRepo: FakeNodeRepo(
          withMempool: [incoming],
          txs: {
            foreignPendingTxId: foreignPending.copyWith(confirmations: 1),
          },
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.sumOfUtxo, BigInt.from(500000));
    });

    test('THROWS amountIsNotPositive with only foreign unconfirmed', () {
      expect(
        _service(
          nodeRepo: FakeNodeRepo(
            withMempool: [incoming],
            txs: {foreignPendingTxId: foreignPending},
          ),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(ExceptionCode.amountIsNotPositive),
      );
    });

    test('THROWS node error of a pending transaction as is', () {
      final error = AppException(code: ExceptionCode.rpcError);
      expect(
        _service(
          nodeRepo: FakeNodeRepo(
            confirmed: [spent],
            withMempool: [ownChange],
            txError: error,
          ),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsA(same(error)),
      );
    });
    test('does not spend a pending one with a foreign input', () async {
      // Ours and a foreign input: not our transaction, may be replaced or
      // dropped by the other side
      final mixed = pendingTx(
        ownPendingTxId,
        from: _ltcMainnetAddress,
        inputs: [(txId: spentTxId, vout: 1), (txId: 'ee' * 32, vout: 0)],
        inputAddresses: [_ltcMainnetAddress, otherSegwit(_network, 3)],
        outputs: [(address: _ltcMainnetAddress, value: 3183700)],
      );
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [utxo(_utxoTxId)],
          withMempool: [utxo(_utxoTxId), ownChange],
          txs: {ownPendingTxId: mixed},
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.accountsUtxos.single.utxo.txHash, _utxoTxId);
    });

    test('spends the change at the end of a chain of own pending', () async {
      // ownPending -> second: the change of the first one is spent by the
      // second one, v1 lists only the change of the second one
      final secondTxId = '2d' * 32;
      final second = pendingTx(
        secondTxId,
        from: _ltcMainnetAddress,
        inputs: [(txId: ownPendingTxId, vout: 1)],
        outputs: [
          (address: _recipient(), value: 200000),
          (address: _ltcMainnetAddress, value: 2982000),
        ],
      );
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [spent],
          withMempool: [
            utxo(secondTxId, vout: 1, value: 2982000, confirmations: 0),
          ],
          txs: {ownPendingTxId: ownPending(), secondTxId: second},
        ),
      );
      final tx = decodeTx(
        await service.createTransaction(params: _params(), masterKey: ''),
      );
      expect(tx.inputs.single.txId, secondTxId);
      expect(tx.inputs.single.txIndex, 1);
    });

    test('spends every output of own pending self-send', () async {
      final selfSend = pendingTx(
        ownPendingTxId,
        from: _ltcMainnetAddress,
        inputs: [(txId: spentTxId, vout: 1)],
        outputs: [
          (address: _ltcMainnetAddress, value: 100000),
          (address: _ltcMainnetAddress, value: 3183700),
        ],
      );
      final service = _service(
        nodeRepo: FakeNodeRepo(
          confirmed: [spent],
          withMempool: [
            utxo(ownPendingTxId, value: 100000, confirmations: 0),
            ownChange,
          ],
          txs: {ownPendingTxId: selfSend},
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.sumOfUtxo, BigInt.from(100000 + 3183700));
      expect(prepared.accountsUtxos, hasLength(2));
    });

    test('does not request the confirmed only list (v2)', () async {
      final service = _service(
        nodeRepo: FakeNodeRepo(
          withMempool: [utxo(_utxoTxId)],
          error: AppException(code: ExceptionCode.rpcError),
        ),
      );
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: _params(),
        masterKey: '',
      );
      expect(prepared.accountsUtxos.single.utxo.txHash, _utxoTxId);
    });

    test('THROWS node error of the mempool UTXO list as is', () {
      final error = AppException(code: ExceptionCode.rpcError);
      expect(
        _service(
          nodeRepo: FakeNodeRepo(
            confirmed: [utxo(_utxoTxId)],
            withMempoolError: error,
          ),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsA(same(error)),
      );
    });
  });
}
