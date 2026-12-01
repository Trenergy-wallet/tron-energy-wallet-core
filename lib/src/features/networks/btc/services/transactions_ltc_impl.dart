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

  /// Inputs, as Litecoin Core picks them (`CWallet::AvailableCoins`,
  /// `IsTrusted`):
  /// - any confirmed output
  /// - outputs of own pending transactions (change, self-send)
  ///
  /// Unconfirmed outputs of foreign transactions are not spent ("unsafe" in
  /// Litecoin Core): if such a transaction gets stuck or dropped, ours would
  /// too, without a way to bump it. The backend does not count them in the
  /// available balance either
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
    // confirmed=false takes the mempool into account: an output spent by a
    // pending transaction is gone, outputs of pending ones are here with 0
    // confirmations
    final unspent = await btcNodeRepo.fetchUtxosV1(
      address: spenderAddress,
      confirmed: false,
    );
    // 2.1 Confirmed ones whoever sent them
    final utxos = unspent.where((u) => u.confirmations > 0).toList();
    // 2.2 Unconfirmed ones of own transactions
    final unconfirmed = unspent.where((u) => u.confirmations == 0);
    for (final txId in {for (final u in unconfirmed) u.txid}) {
      final tx = await btcNodeRepo.fetchTransaction(txId: txId);
      // Own: every input is ours
      final isOwn =
          tx.vin.isNotEmpty &&
          tx.vin.every(
            (v) => v.isAddress && v.addresses.contains(spenderAddress),
          );
      // A confirmed one is spent too: on a new block /tx already sees the
      // confirmation, the list does not yet
      if (tx.isPending && !isOwn) {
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
