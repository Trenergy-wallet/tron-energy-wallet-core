import 'dart:async';

import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:meta/meta.dart';
import 'package:tr_logger/tr_logger.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// Transactions Service
///
/// Provides services for creating and signing Litecoin (native SegWit)
/// transactions. Litecoin Core rejects replacements by default
/// (`-mempoolreplacement` is off, a conflict is `txn-mempool-conflict`), so a
/// pending transaction is never replaced: the next one spends its unconfirmed
/// change (a chain of transactions)
///
/// The common part with Bitcoin is in [UtxoSigningKeyCreator]
class TransactionsServiceLTCImpl
    with UtxoSigningKeyCreator, SingingKeyCreatorLTC {
  /// Transactions Service
  ///
  /// Provides services for creating and signing Litecoin transactions
  TransactionsServiceLTCImpl({
    required this.network,
    required this.btcNodeRepo,
    required this.getSigningKey,
    required this.estimateFee,
    TRLogger? logger,
  }) {
    this.logger = logger ?? InAppLogger();
  }

  /// Litecoin network used by the service
  @override
  final LitecoinNetwork network;

  @override
  final String name = 'TransactionsServiceLTCImpl';

  @protected
  @override
  final BTCNodeRepo btcNodeRepo;

  /// Get the mnemonic as String
  @protected
  @override
  final Future<String> Function(String masterKey) getSigningKey;

  @protected
  @override
  late final TRLogger logger;

  @protected
  @override
  final UtxoEstimateFee estimateFee;
}

/// Litecoin: no RBF, unconfirmed change of own transactions is spent
mixin SingingKeyCreatorLTC on UtxoSigningKeyCreator {
  @override
  AppBlockchain get appBlockchain => AppBlockchain.litecoin;

  /// Replacement is impossible anyway, don't signal it
  @protected
  @override
  bool get signalRbf => false;

  /// Inputs:
  /// - confirmed outputs not spent by a pending transaction yet
  /// - outputs of own pending transactions (change, self-send)
  ///
  /// Unconfirmed outputs of foreign transactions are not spent: if such a
  /// transaction gets stuck, ours would get stuck too, without a way to bump
  /// it. The backend does not count them in the available balance either
  @override
  Future<PreparedUtxoTransaction> prepareTransactionAndCalculateSize({
    required TransferParamsBTC params,
    required String masterKey,
  }) async {
    if (params.txIdToPumpFeeBTC != null) {
      throw AppException(
        message: 'Fee bump (RBF) is not supported on $appBlockchain',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }
    final (
      :senderPrivateKey,
      :publicKey,
      :spender,
      :spenderAddress,
      :recipient,
    ) = await prepareSenderOrThrow(
      params: params,
      masterKey: masterKey,
    );

    // 2. Inputs
    // confirmed=true ignores the mempool: an output spent by a pending
    // transaction is still here
    final confirmed = await btcNodeRepo.fetchUtxosV2(
      address: spenderAddress,
      confirmed: true,
    );
    // confirmed=false takes it into account: an output spent by a pending
    // transaction is gone, its change is here with 0 confirmations
    final withMempool = await btcNodeRepo.fetchUtxosV1(
      address: spenderAddress,
      confirmed: false,
    );
    final unspentInMempool = {for (final u in withMempool) (u.txid, u.vout)};
    // 2.1 Confirmed ones not spent by a pending transaction. If v1 lags
    // behind, the node rejects the conflict, no funds are lost
    final utxos = confirmed
        .where((u) => unspentInMempool.contains((u.txid, u.vout)))
        .toList();
    if (utxos.length < confirmed.length) {
      logger.logInfoMessage(
        name,
        'spent by pending transactions: '
        '${confirmed.length - utxos.length} confirmed outputs',
      );
    }
    // 2.2 Unconfirmed outputs of own pending transactions. v2 may already
    // see an output confirmed while v1 lags behind: it is taken once
    final selected = {for (final u in utxos) (u.txid, u.vout)};
    final unconfirmed = withMempool.where(
      (u) => u.confirmations == 0 && !selected.contains((u.txid, u.vout)),
    );
    for (final txId in {for (final u in unconfirmed) u.txid}) {
      final tx = await btcNodeRepo.fetchTransaction(txId: txId);
      // Own: every input is ours. The node sometimes shows a confirmed
      // transaction as unconfirmed, then v2 has its outputs soon
      final isOwnPending =
          tx.isPending &&
          tx.vin.isNotEmpty &&
          tx.vin.every(
            (v) => v.isAddress && v.addresses.contains(spenderAddress),
          );
      if (!isOwnPending) {
        logger.logInfoMessage(name, 'skip unconfirmed outputs of $txId');
        continue;
      }
      logger.logInfoMessage(name, 'spend unconfirmed outputs of $txId');
      utxos.addAll(unconfirmed.where((u) => u.txid == txId));
    }
    final accountsUtxos = toUtxosWithAddress(
      utxos: utxos,
      spender: spender,
      publicKey: publicKey,
    );
    // Total sum of all inputs
    final sumOfUtxo = accountsUtxos.sumOfUtxosValue();
    logger.logInfoMessage(name, 'sumOfUtxo: $sumOfUtxo');
    // Nothing to spend
    if (sumOfUtxo == BigInt.zero) {
      throw AppException(
        message: 'sumOfUtxo is zero',
        code: ExceptionCode.amountIsNotPositive,
      );
    }
    logger.logInfoMessage(
      name,
      'will send from $spenderAddress on ${network.identifier}',
    );

    // 3. Outputs
    final outPuts = <BitcoinOutput>[
      BitcoinOutput(
        address: recipient,
        value: BtcUtils.toSatoshi(params.amount.toString()),
      ),
    ];
    // OP_RETURN
    final memo = convertMessageForOpReturn(params.message, logger);
    // 4.1 Calculate transaction size
    final transactionVSize = estimateVSize(
      utxos: accountsUtxos,
      outputs: outPuts,
      spender: spender,
      memo: memo,
    );
    return (
      transactionVSize: transactionVSize,
      // Nothing is replaced: pending transactions stay, their change is spent
      replacedTransactions: const <TransactionBtcNode>[],
      sumOfUtxo: sumOfUtxo,
      sumOfOutputs: outPuts.single.value,
      outPuts: outPuts,
      spender: spender,
      accountsUtxos: accountsUtxos,
      senderPrivateKey: senderPrivateKey,
      memo: memo,
      maxRbfTransactionFeeRatePer1B: 0,
    );
  }
}
