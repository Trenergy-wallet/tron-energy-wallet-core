// Linter bug
// ignore_for_file: simplify_variable_pattern

import 'dart:async';
import 'dart:math';

import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:meta/meta.dart';
import 'package:tr_logger/tr_logger.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// Transactions Service
///
/// Provides services for creating and signing Bitcoin (Taproot) transactions.
/// An own pending transaction is replaced (RBF): its outputs are carried into
/// the new one with a higher fee
///
/// The common part with Litecoin is in [UtxoSigningKeyCreator]
class TransactionsServiceBTCImpl
    with UtxoSigningKeyCreator, SingingKeyCreatorBTC {
  /// Transactions Service
  ///
  /// Provides services for creating and signing Bitcoin transactions
  TransactionsServiceBTCImpl({
    required this.network,
    required this.btcNodeRepo,
    required this.getSigningKey,
    required this.estimateFee,
    TRLogger? logger,
  }) {
    this.logger = logger ?? InAppLogger();
  }

  /// Bitcoin network used by the service
  @override
  final BitcoinNetwork network;

  @override
  final String name = 'TransactionsServiceBTCImpl';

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

/// Bitcoin: inputs signal RBF, an own pending transaction is replaced
mixin SingingKeyCreatorBTC on UtxoSigningKeyCreator {
  @override
  AppBlockchain get appBlockchain => AppBlockchain.bitcoin;

  @protected
  @override
  bool get signalRbf => true;

  @override
  Future<PreparedUtxoTransaction> prepareTransactionAndCalculateSize({
    required TransferParamsBTC params,
    required String masterKey,
  }) async {
    final (
      senderPrivateKey: senderPrivateKey,
      publicKey: publicKey,
      spender: spender,
      spenderAddress: spenderAddressStr,
      recipient: addressToSend,
    ) = await prepareSenderOrThrow(
      params: params,
      masterKey: masterKey,
    );
    // Message that will be recorded in the transaction
    // for txIdToPumpFeeBTC we get it from the node
    var messageToInclude = params.txIdToPumpFeeBTC == null
        ? params.message
        : null;

    // 1. Selecting the spender
    // We can take the balance from any of them or from multiple
    final spenders = <BitcoinBaseAddress>[spender];
    // 2. Getting unspent outputs (UTXO)
    // Inputs that will be spent (Unspent Transaction Outputs)
    final accountsUtxos = <UtxoWithAddress>[];
    // Outputs that are already linked in unconfirmed transactions
    final pendingUtxos = <AppUtxo>[];

    // loop each spenders address and get utxos and add to accountsUtxos
    for (final i in spenders) {
      // 2.1 Retrieve inputs from the node
      final utxos = await btcNodeRepo.fetchUtxosV2(
        address: i.toAddress(network),
        confirmed: true,
      );
      // 2.2 Convert them into a model for the builder
      accountsUtxos.addAll(
        toUtxosWithAddress(utxos: utxos, spender: i, publicKey: publicKey),
      );
      // 2.3 Prepare outputs for RBF
      // The node has a cache, so we forcibly request confirmed inputs via
      // v2 API and unconfirmed via v1
      final utxosPending = await btcNodeRepo.fetchUtxosV1(
        address: i.toAddress(network),
        confirmed: false,
      );
      pendingUtxos.addAll(utxosPending.where((e) => e.confirmations == 0));
    }
    if (pendingUtxos.isNotEmpty) {
      logger.logInfoMessage(
        name,
        'pending transactions: '
        '${pendingUtxos.map((e) => e.txid).join(',')}',
      );
    }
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
      'will send from $spenderAddressStr on ${network.identifier}',
    );

    // 3. Assembling outputs (BitcoinOutput)
    // 3.1 Add the main transaction output
    final outPuts = <BitcoinOutput>[
      // If we are only bumping the fee for txIdToPumpFeeBTC this
      // output is not added - data for this transaction will be taken
      // from the endpoint
      if (params.txIdToPumpFeeBTC == null)
        BitcoinOutput(
          address: addressToSend,
          value: BtcUtils.toSatoshi(params.amount.toString()),
        ),
    ];
    // 3.2 Add our RBF unconfirmed transactions to the outputs
    final pendingTransactions = <TransactionBtcNode>[];
    // 3.2.1 Get information about each such transaction
    for (final utxo in pendingUtxos) {
      final tx = await btcNodeRepo.fetchTransaction(txId: utxo.txid);
      // Sometimes the node glitches and shows confirmed transactions as
      // unconfirmed, we additionally check that the transaction indeed
      // has no confirmations yet
      if (tx.isPending) pendingTransactions.add(tx);
    }
    // 3.3 Clean the transaction list of those that use inputs
    // which we do not engage
    pendingTransactions.retainWhere(
      (pt) => pt.vin.any(
        (v) => accountsUtxos.any((accUtxo) => accUtxo.utxo.txHash == v.txId),
      ),
    );

    // If the requested transaction for fee bump is not in the
    // unconfirmed list, exit
    if (params.txIdToPumpFeeBTC != null &&
        !pendingTransactions.any((e) => e.txId == params.txIdToPumpFeeBTC)) {
      throw AppException(
        message:
            'Tx with id ${params.txIdToPumpFeeBTC} is not in pending '
            'transactions',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }

    var maxRbfTransactionFeeRate = 0;

    // Transactions we actually replace: they spend our inputs, so the new
    // transaction must outbid them both by fee rate and by absolute fee
    final replacedRbfTransactions = <TransactionBtcNode>[];
    // 3.4 Process all remaining unconfirmed transactions
    for (final pendingTransaction in pendingTransactions) {
      // If a non-RBF transaction has locked our outputs, then there’s
      // nothing we can do
      if (!pendingTransaction.rbf) {
        throw AppException(
          message:
              'Non rbf transaction is pending: '
              '${pendingTransaction.txId}',
          code: ExceptionCode.unableToCreateTransaction,
        );
      }
      // 3.5 From pending transactions, select the outputs we need
      // message is not taken here (it will be used only when bumping fee
      // of existing transaction)
      final outputsRbfToAdd = pendingTransaction.onlyTransfersToOutputsOrThrow(
        network: network,
        includeMessage: params.txIdToPumpFeeBTC != null,
        senderAddress: spenderAddressStr,
        logger: logger,
      );
      // Here we need to calculate the fee rate with which the previous
      // transaction was sent
      // Outputs may be empty even for our own transaction (a self-send:
      // every vout goes back to us), but we still replace it
      if (pendingTransaction.isSentFrom(spenderAddressStr) &&
          pendingTransaction.fees != null) {
        replacedRbfTransactions.add(pendingTransaction);
        // For all comparisons, use vSize
        // https://learnmeabitcoin.com/technical/transaction/size/
        maxRbfTransactionFeeRate = max(
          (pendingTransaction.fees! / pendingTransaction.vSize).ceil(),
          maxRbfTransactionFeeRate,
        );
        // If we have an RBF transaction whose inputs we use,
        // add 1 sat/vB more so it definitely replaces the previous one
        if (maxRbfTransactionFeeRate > 0) maxRbfTransactionFeeRate++;

        logger.logInfoMessage(
          '_SingingKeyCreatorBTC',
          'RBF maxRbfTransactionFeeRate = '
              '$maxRbfTransactionFeeRate, tx: ${pendingTransaction.txId},'
              ' fees: ${pendingTransaction.fees}, vSize: '
              '${pendingTransaction.vSize}',
        );
      }

      // Save in the log exactly what we want to add to outputs
      for (final output in outputsRbfToAdd.outputs) {
        logger.logInfoMessage(
          name,
          'Will add output from '
          '${pendingTransaction.txId}: value ${output.value} to '
          '${output.address.toAddress(network)}',
        );
      }
      outPuts.addAll(outputsRbfToAdd.outputs);
      // Take the comment if we are only bumping the fee
      if (pendingTransaction.txId == params.txIdToPumpFeeBTC) {
        messageToInclude = outputsRbfToAdd.message;
        if (messageToInclude != null) {
          logger.logInfoMessage(name, 'Use message: $messageToInclude');
        }
      }
    }
    // It is illogical to create a transaction from only change output,
    // something went wrong
    if (outPuts.isEmpty) {
      throw AppException(
        message: 'Outputs is empty',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }
    // OP_RETURN
    final memo = convertMessageForOpReturn(messageToInclude, logger);
    // SUM OF OUTOUT AMOUNTS
    final sumOfOutputs = outPuts.fold(
      BigInt.zero,
      (previousValue, element) => previousValue + element.value,
    );
    // 4 Fee calculation
    // 4.1 Calculate transaction size
    final transactionVSize = estimateVSize(
      utxos: accountsUtxos,
      outputs: outPuts,
      spender: spender,
      memo: memo,
    );
    return (
      transactionVSize: transactionVSize,
      replacedTransactions: replacedRbfTransactions,
      sumOfUtxo: sumOfUtxo,
      sumOfOutputs: sumOfOutputs,
      outPuts: outPuts,
      spender: spender,
      accountsUtxos: accountsUtxos,
      senderPrivateKey: senderPrivateKey,
      memo: memo,
      maxRbfTransactionFeeRatePer1B: maxRbfTransactionFeeRate,
    );
  }
}
