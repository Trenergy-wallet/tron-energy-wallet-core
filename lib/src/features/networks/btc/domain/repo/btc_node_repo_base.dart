import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// BTC Node Interface
///
/// The methods throw on a failure, the service passes the exception on to its
/// caller as is
abstract interface class BTCNodeRepo {
  /// Get utxos for address = Api v1
  ///
  /// [confirmed] false or null - all unspent outputs with the mempool taken
  /// into account (Blockbook `/api/v1/utxo/<address>?confirmed=false`):
  /// outputs spent by unconfirmed transactions are not listed, outputs of
  /// unconfirmed transactions are, with 0 confirmations.
  /// [TransactionsServiceLTCImpl] relies on it: a confirmed output missing
  /// here is treated as spent by a pending transaction
  Future<List<AppUtxo>> fetchUtxosV1({
    required String address,
    bool? confirmed,
  });

  /// Get utxos for address = Api v2
  ///
  /// [confirmed] true - only confirmed outputs. An output spent by an
  /// unconfirmed transaction may still be listed (Blockbook ignores the
  /// mempool here)
  Future<List<AppUtxo>> fetchUtxosV2({
    required String address,
    bool? confirmed,
  });

  /// Transaction information
  Future<TransactionBtcNode> fetchTransaction({required String txId});
}
