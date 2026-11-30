import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:blockchain_utils/blockchain_utils.dart'
    hide Either, Left, Right;
import 'package:test/test.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// Public BIP-39 test vector, not a real wallet
const testMnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon about';

/// Node: [confirmed] - v2 `confirmed=true` (does not see the mempool),
/// [withMempool] - v1 `confirmed=false`, [txs] - transactions by id
final class FakeNodeRepo implements BTCNodeRepo {
  FakeNodeRepo({
    this.confirmed = const [],
    List<AppUtxo>? withMempool,
    this.txs = const {},
    this.error,
    this.withMempoolError,
    this.txError,
  }) : withMempool = withMempool ?? confirmed;

  final List<AppUtxo> confirmed;

  final List<AppUtxo> withMempool;

  final Map<String, TransactionBtcNode> txs;

  /// Error of [fetchUtxosV2]
  final AppExceptionWithCode? error;

  /// Error of [fetchUtxosV1]
  final AppExceptionWithCode? withMempoolError;

  /// Error of [fetchTransaction]
  final AppExceptionWithCode? txError;

  @override
  Future<List<AppUtxo>> fetchUtxosV2({
    required String address,
    bool? confirmed,
  }) async => error != null ? throw error! : this.confirmed;

  @override
  Future<List<AppUtxo>> fetchUtxosV1({
    required String address,
    bool? confirmed,
  }) async => withMempoolError != null ? throw withMempoolError! : withMempool;

  @override
  Future<TransactionBtcNode> fetchTransaction({required String txId}) async =>
      txError != null
      ? throw txError!
      : txs[txId] ?? (throw StateError('no tx $txId'));
}

/// UTXO of [txid]:[vout], confirmed when [confirmations] > 0
AppUtxo utxo(
  String txid, {
  int vout = 0,
  int value = 1000000,
  int confirmations = 10,
}) => AppUtxo(
  txid: txid,
  vout: vout,
  value: BigInt.from(value),
  height: confirmations > 0 ? 1 : CoreConsts.invalidIntValue,
  confirmations: confirmations,
);

/// Pending transaction [txId] spending [inputs] of [from] into [outputs]
///
/// [inputAddresses] - address of each input instead of [from]
TransactionBtcNode pendingTx(
  String txId, {
  required String from,
  required List<({String txId, int vout})> inputs,
  List<String>? inputAddresses,
  required List<({String address, int value})> outputs,
  bool rbf = true,
  int fees = 705,
  int vSize = 141,
  int confirmations = 0,
}) => TransactionBtcNode(
  txId: txId,
  vin: [
    for (final (n, input) in inputs.indexed)
      Vin(
        txId: input.txId,
        vout: input.vout,
        sequence: rbf ? 0xfffffffd : 0xffffffff,
        n: n,
        addresses: [inputAddresses?[n] ?? from],
        isAddress: true,
        valueInSatoshi: 0,
      ),
  ],
  vout: [
    for (final (n, output) in outputs.indexed)
      Vout(
        valueInSatoshi: output.value,
        n: n,
        hex: '',
        addresses: [output.address],
        isAddress: true,
      ),
  ],
  blockHeight: CoreConsts.invalidIntValue,
  confirmations: confirmations,
  rbf: rbf,
  fees: fees,
  size: 222,
  vSize: vSize,
);

const testFees = Fees(fastestFee: 20, halfHourFee: 10, economyFee: 5);

EstimateFeeModel testEstimate([Fees fees = testFees]) => EstimateFeeModel(
  fee: BigRational.zero,
  energy: 0,
  fees: fees,
  txDustThreshold: BigInt.from(546),
);

/// Estimate fee callback: [fees] or [error], [amounts] collects the amounts
UtxoEstimateFee testEstimateFee({
  Fees fees = testFees,
  AppExceptionWithCode? error,
  List<String>? amounts,
}) =>
    ({
      required amount,
      required appBlockchain,
      required tokenWalletType,
      recipientAddress,
      tokenContractAddress,
    }) async {
      amounts?.add(amount);
      return error != null ? throw error : testEstimate(fees);
    };

/// Native SegWit address of another key
String otherSegwit(BasedUtxoNetwork network, [int seed = 1]) =>
    ECPrivate.fromBytes(
      List.filled(32, seed),
    ).getPublic().toSegwitAddress().toAddress(network);

/// [message] - a part of the message: tells apart the checks with one code
Matcher throwsCode(ExceptionCode code, [String? message]) => throwsA(
  isA<AppExceptionWithCode>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.message, 'message', contains(message ?? '')),
);

/// Signed transaction [raw] decoded
BtcTransaction decodeTx(String raw) =>
    BtcTransaction.deserialize(BytesUtils.fromHexString(raw));

/// Amount sent to [address] by [tx]
BigInt sentTo(BtcTransaction tx, String address, BasedUtxoNetwork network) {
  final script = BitcoinNetworkAddress.parse(
    address: address,
    network: network,
  ).baseAddress.toScriptPubKey();
  return tx.outputs
      .where((o) => o.scriptPubKey == script)
      .fold(BigInt.zero, (sum, o) => sum + o.amount);
}
