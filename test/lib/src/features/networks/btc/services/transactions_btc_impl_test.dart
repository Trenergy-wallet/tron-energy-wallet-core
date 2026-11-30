import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:blockchain_utils/blockchain_utils.dart'
    hide Either, Left, Right;
import 'package:test/test.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

import 'utxo_fakes.dart';

/// m/86'/0'/0'/0/0 of [testMnemonic] (BIP-86 test vector)
const _btcTaprootAddress =
    'bc1p5cyxnuxmeuwuvkwfem96lqzszd02n6xdcjrs20cac6yqjjwudpxqkedrcr';

/// m/84'/0'/0'/0/0 of [testMnemonic] (BIP-84 test vector)
const _btcSegwitAddress = 'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu';

const BitcoinNetwork _network = BitcoinNetwork.mainnet;

final String _confirmedTxId = 'aa' * 32;
final String _pendingTxId = 'bb' * 32;

TransactionsServiceBTCImpl _service({
  String mnemonic = testMnemonic,
  BTCNodeRepo? nodeRepo,
}) => TransactionsServiceBTCImpl(
  network: _network,
  btcNodeRepo: nodeRepo ?? FakeNodeRepo(confirmed: [utxo(_confirmedTxId)]),
  getSigningKey: (_) async => mnemonic,
  estimateFee: testEstimateFee(),
);

TransferParamsBTC _params({
  String to = _btcSegwitAddress,
  String amount = '0.001',
  AppBlockchain appBlockchain = AppBlockchain.bitcoin,
  String? txIdToPumpFeeBTC,
}) => TransferParamsBTC(
  to: to,
  from: _btcTaprootAddress,
  amount: BigRational.parseDecimal(amount),
  tokenWalletType: TokenWalletType.master,
  feeType: FeeType.optimal,
  appBlockchain: appBlockchain,
  txIdToPumpFeeBTC: txIdToPumpFeeBTC,
);

/// Our pending RBF transaction: 100000 to the recipient, change to us
///
/// [recipient] - address of the transfer output, [fees] / [vSize] - of the
/// pending transaction
FakeNodeRepo _nodeWithPending({
  bool rbf = true,
  String? from,
  String? inputTxId,
  String recipient = _btcSegwitAddress,
  int fees = 705,
  int vSize = 141,
}) => FakeNodeRepo(
  confirmed: [utxo(_confirmedTxId)],
  withMempool: [utxo(_pendingTxId, vout: 1, value: 899295, confirmations: 0)],
  txs: {
    _pendingTxId: pendingTx(
      _pendingTxId,
      from: from ?? _btcTaprootAddress,
      inputs: [(txId: inputTxId ?? _confirmedTxId, vout: 0)],
      outputs: [
        (address: recipient, value: 100000),
        (address: _btcTaprootAddress, value: 899295),
      ],
      rbf: rbf,
      fees: fees,
      vSize: vSize,
    ),
  },
);

void main() {
  group('TransactionsServiceBTCImpl.initializeWalletAndGetInfo', () {
    test('Taproot address', () async {
      final service = _service();
      expect(service.appBlockchain, AppBlockchain.bitcoin);
      final info = await service.initializeWalletAndGetInfo(masterKey: '');
      expect(info.address, _btcTaprootAddress);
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

  test('TransactionsServiceBTCImpl.spenderAddress: Taproot', () {
    final publicKey = ECPrivate.fromBytes(List.filled(32, 1)).getPublic();
    expect(_service().spenderAddress(publicKey), isA<P2trAddress>());
  });

  group('TransactionsServiceBTCImpl.createTransaction', () {
    test('builds Taproot transaction signalling RBF', () async {
      final tx = decodeTx(
        await _service().createTransaction(params: _params(), masterKey: ''),
      );
      // Taproot key path witness: a single Schnorr signature
      expect(tx.witnesses.single.stack, hasLength(1));
      expect(tx.outputs, hasLength(2));
      expect(
        tx.inputs.single.sequence,
        BitcoinOpCodeConst.replaceByFeeSequence,
      );
    });

    test('replaces own pending transaction carrying its outputs', () async {
      final service = _service(nodeRepo: _nodeWithPending());
      final params = _params(amount: '0.002');
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: params,
        masterKey: '',
      );
      // ceil(705 / 141) + 1
      expect(prepared.maxRbfTransactionFeeRatePer1B, 6);
      expect(prepared.replacedTransactions.single.txId, _pendingTxId);

      final tx = decodeTx(
        await service.createTransaction(params: params, masterKey: ''),
      );
      // The same input as the replaced one, not its change
      expect(tx.inputs.single.txId, _confirmedTxId);
      expect(
        sentTo(tx, _btcSegwitAddress, _network),
        BigInt.from(100000 + 200000),
      );
      final change = sentTo(tx, _btcTaprootAddress, _network);
      final fee = BigInt.from(1000000 - 300000) - change;
      // optimal = 10 sat/vB is above the replacement rate
      expect(fee, BigInt.from(10 * prepared.transactionVSize));
      expect(fee > BigInt.from(705), isTrue);
    });

    test('ignores incoming unconfirmed non-RBF transaction', () async {
      // Foreign input: it does not spend ours, nothing to replace
      final service = _service(
        nodeRepo: _nodeWithPending(
          rbf: false,
          from: otherSegwit(_network, 2),
          inputTxId: 'dd' * 32,
        ),
      );
      final tx = decodeTx(
        await service.createTransaction(params: _params(), masterKey: ''),
      );
      expect(tx.inputs.single.txId, _confirmedTxId);
      expect(sentTo(tx, _btcSegwitAddress, _network), BigInt.from(100000));
    });

    test('THROWS unableToCreateTransaction for own non-RBF pending', () {
      expect(
        _service(
          nodeRepo: _nodeWithPending(rbf: false),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(
          ExceptionCode.unableToCreateTransaction,
          'Non rbf transaction is pending',
        ),
      );
    });

    test('THROWS unableToCreateTransaction to bump unknown tx', () {
      expect(
        _service().createTransaction(
          params: TransferParamsBTC(
            to: _btcSegwitAddress,
            from: _btcTaprootAddress,
            amount: BigRational.parseDecimal('0.001'),
            tokenWalletType: TokenWalletType.master,
            feeType: FeeType.optimal,
            txIdToPumpFeeBTC: 'cc' * 32,
          ),
          masterKey: '',
        ),
        throwsCode(
          ExceptionCode.unableToCreateTransaction,
          'is not in pending',
        ),
      );
    });

    test('THROWS AppIncorrectBlockchainException for litecoin params', () {
      expect(
        _service().createTransaction(
          params: _params(appBlockchain: AppBlockchain.litecoin),
          masterKey: '',
        ),
        throwsA(isA<AppIncorrectBlockchainException>()),
      );
    });

    test('THROWS unableToCreateTransaction for litecoin recipient', () {
      expect(
        _service().createTransaction(
          params: _params(to: otherSegwit(LitecoinNetwork.mainnet)),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.unableToCreateTransaction),
      );
    });
    test('bumps fee of own pending transaction, no new output', () async {
      final service = _service(nodeRepo: _nodeWithPending());
      final params = _params(txIdToPumpFeeBTC: _pendingTxId);
      final prepared = await service.prepareTransactionAndCalculateSize(
        params: params,
        masterKey: '',
      );
      final tx = decodeTx(
        await service.createTransaction(params: params, masterKey: ''),
      );
      expect(tx.inputs.single.txId, _confirmedTxId);
      // Only the output of the pending transaction and the change
      expect(tx.outputs, hasLength(2));
      expect(sentTo(tx, _btcSegwitAddress, _network), BigInt.from(100000));
      final fee =
          BigInt.from(1000000 - 100000) -
          sentTo(tx, _btcTaprootAddress, _network);
      expect(fee, BigInt.from(10 * prepared.transactionVSize));
    });

    test('THROWS unableToCreateTransaction when the replaced fee is not '
        'outbid', () {
      // A huge pending transaction: its rate is low, its absolute fee is not
      expect(
        _service(
          nodeRepo: _nodeWithPending(fees: 100000, vSize: 100000),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(ExceptionCode.unableToCreateTransaction, 'less or equal'),
      );
    });

    test('THROWS unableToCreateTransaction to bump a self-send', () {
      // Every output of the pending one is ours: nothing to send
      expect(
        _service(
          nodeRepo: _nodeWithPending(recipient: _btcTaprootAddress),
        ).createTransaction(
          params: _params(txIdToPumpFeeBTC: _pendingTxId),
          masterKey: '',
        ),
        throwsCode(ExceptionCode.unableToCreateTransaction, 'Outputs is empty'),
      );
    });

    test('THROWS unableToCreateTransaction for pending output of another '
        'network', () {
      expect(
        _service(
          nodeRepo: _nodeWithPending(
            recipient: otherSegwit(LitecoinNetwork.mainnet),
          ),
        ).createTransaction(params: _params(), masterKey: ''),
        throwsCode(
          ExceptionCode.unableToCreateTransaction,
          'Unsupported output address',
        ),
      );
    });

    test('THROWS node errors as is', () {
      final error = AppException(code: ExceptionCode.rpcError);
      for (final node in [
        FakeNodeRepo(error: error),
        FakeNodeRepo(
          confirmed: [utxo(_confirmedTxId)],
          withMempoolError: error,
        ),
      ]) {
        expect(
          _service(
            nodeRepo: node,
          ).createTransaction(params: _params(), masterKey: ''),
          throwsA(same(error)),
        );
      }
    });
  });
}
