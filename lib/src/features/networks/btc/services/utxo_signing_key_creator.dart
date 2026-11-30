// Linter bug
// ignore_for_file: simplify_variable_pattern

import 'dart:async';
import 'dart:math';

import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:blockchain_utils/blockchain_utils.dart';
import 'package:meta/meta.dart';
import 'package:tr_logger/tr_logger.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// 2.4. Estimate Tx Energy Fee
///
/// For UTXO blockchains the fees section shows the cost in sat/vB (satoshis
/// per ONE virtual byte). `amount` - decimal notation without an exponent
/// (`BigRational.toDecimal`), a double loses precision and writes small
/// amounts as `1e-7`
typedef UtxoEstimateFee =
    Future<EstimateFeeModel> Function({
      required String amount,
      required AppBlockchain appBlockchain,
      required TokenWalletType tokenWalletType,
      String? recipientAddress,
      String? tokenContractAddress,
    });

/// Transaction prepared by
/// [UtxoSigningKeyCreator.prepareTransactionAndCalculateSize]
///
/// `replacedTransactions` - replaced RBF transactions, the new one must
/// outbid their sum of fees. `maxRbfTransactionFeeRatePer1B` - minimal fee
/// rate that replaces them. Empty and 0 without RBF (Litecoin)
typedef PreparedUtxoTransaction = ({
  int transactionVSize,
  List<TransactionBtcNode> replacedTransactions,
  BigInt sumOfUtxo,
  BigInt sumOfOutputs,
  List<BitcoinOutput> outPuts,
  BitcoinBaseAddress spender,
  List<UtxoWithAddress> accountsUtxos,
  ECPrivate senderPrivateKey,
  int maxRbfTransactionFeeRatePer1B,
  String? memo,
});

/// Common part of the UTXO transactions services (Bitcoin, Litecoin): keys,
/// wallet address, fee, change, building and signing
///
/// How inputs are selected and what happens to own pending transactions
/// differs by blockchain, it is in the blockchain mixin applied on top of
/// this one: [SingingKeyCreatorBTC] (RBF), [SingingKeyCreatorLTC] (no RBF,
/// spends unconfirmed change)
mixin UtxoSigningKeyCreator implements TransactionsService<TransferParamsBTC> {
  /// Blockchain
  @override
  AppBlockchain get appBlockchain;

  /// Name
  @protected
  String get name;

  /// Logger
  @protected
  TRLogger get logger;

  /// Signer
  @protected
  Future<String> Function(String masterKey) get getSigningKey;

  /// BtcNodeRepo
  @protected
  BTCNodeRepo get btcNodeRepo;

  /// 2.4. Estimate Tx Energy Fee
  @protected
  UtxoEstimateFee get estimateFee;

  /// Which network we are working on
  BasedUtxoNetwork get network;

  /// Inputs signal BIP-125 replaceability
  @protected
  bool get signalRbf;

  /// All calculations we are forced to perform to determine
  /// the transaction size
  ///
  /// THROWS
  Future<PreparedUtxoTransaction> prepareTransactionAndCalculateSize({
    required TransferParamsBTC params,
    required String masterKey,
  });

  @override
  Future<String> createTransaction({
    required TransferParamsBTC params,
    required String masterKey,
  }) async {
    String? signedTransaction;

    if (params.amount <= BigRational.zero) {
      throw AppException(
        message:
            'unable to create transaction: amount is not valid: '
            '${params.amount}',
        code: ExceptionCode.amountIsNotPositive,
      );
    }
    final (
      transactionVSize: transactionVSize,
      replacedTransactions: replacedTransactions,
      sumOfUtxo: sumOfUtxo,
      sumOfOutputs: sumOfOutputs,
      outPuts: outPuts,
      spender: spender,
      accountsUtxos: accountsUtxos,
      senderPrivateKey: senderPrivateKey,
      memo: memo,
      maxRbfTransactionFeeRatePer1B: maxRbfTransactionFeeRatePer1vB,
    ) = await prepareTransactionAndCalculateSize(
      params: params,
      masterKey: masterKey,
    );
    // 4.2 Get fee rates per byte from the backend
    final networkEstimate = await estimateFee(
      // Ok to send amount here, bs we operate with rates per vB not
      // calculated fee by backend
      amount: params.amount.toDecimal(),
      appBlockchain: appBlockchain,
      tokenWalletType: params.tokenWalletType,
    );
    if (networkEstimate.fees == Fees.invalid) {
      throw AppException(
        message: '$appBlockchain fees are invalid: ${networkEstimate.fees}',
        code: ExceptionCode.amountIsNotPositive,
      );
    }

    // 4.3.1 Choose the appropriate fee rate based on the user's selection in
    // the UI
    // If we reached this point, feeTypeBTC is already not null since it was
    // checked earlier
    final feePer1vBCurrent = networkEstimate.fees.feeForType(params.feeType);

    // 4.3.1 If we got an approved model, check if the fees were changed
    if (params.userApprovedFee != null) {
      final feePer1vUserSelected = params.userApprovedFee!.fees.feeForType(
        params.feeType,
      );
      logger.logInfoMessage(
        name,
        'FeeType: ${params.feeType}, user selected fee: $feePer1vUserSelected,'
        ' current in blockchain: $feePer1vBCurrent',
      );
      if (feePer1vBCurrent > feePer1vUserSelected) {
        throw AppFeeChangedException(params.userApprovedFee!, networkEstimate);
      }
    }
    // 4.3.3 Choose which transaction fee cost to use: either the one
    // currently in the network [feePer1vBCurent] or the one that was already
    // in the rbf transaction (0 without RBF)
    final feePer1vB = max(feePer1vBCurrent, maxRbfTransactionFeeRatePer1vB);

    if (feePer1vB < networkEstimate.fees.economyFee) {
      throw AppException(
        message: 'Fee is too low: $feePer1vB',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }

    // 4.4 Final fee amount
    var fee = BigInt.from(feePer1vB * transactionVSize);
    // 4.5 If we use RBF inputs, it's mandatory to check that the fee in the
    // new transaction  is higher than in the previous one
    // RBF = a transaction with a higher fee replaces one with a lower fee,
    // given they share inputs. Without RBF there are no replaced ones
    final feesInReplacedRbfTransactions = replacedTransactions.fold(
      0,
      (prev, next) => prev + next.fees!,
    );
    if (BigInt.from(feesInReplacedRbfTransactions).compareTo(fee) >= 0) {
      throw AppException(
        message:
            'New transaction fee $fee is less or equal sum of '
            'replaced RBF transactions: $feesInReplacedRbfTransactions',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }
    logger.logInfoMessage(
      name,
      'createTransactionOrThrow: fee per vB: $feePer1vB, total fee: '
      '$fee ${replacedTransactions.isNotEmpty ? ''
                ', was $feesInReplacedRbfTransactions' : ''}',
    );
    // 5 Calculate change
    // changeValue - the amount returned back as change
    var changeValue = sumOfUtxo - (sumOfOutputs + fee);
    logger.logInfoMessage(
      name,
      'createTransactionOrThrow: changeValue: $changeValue',
    );
    if (changeValue.isNegative || fee.isNegative) {
      throw AppException(
        message: 'Not enough balance: changeValue: $changeValue, fee: $fee',
        code: ExceptionCode.amountIsNotPositive,
      );
    }
    // We can not add too small (dust) amount to the output
    if (changeValue < networkEstimate.txDustThreshold &&
        changeValue > BigInt.zero) {
      logger.logWarning(
        name,
        'createTransactionOrThrow: dust output detected: $changeValue, '
        'will add dust to the fee. Fee before $fee',
      );
      fee += changeValue;
      logger.logWarning(name, 'createTransactionOrThrow: new fee: $fee');
      changeValue = sumOfUtxo - (sumOfOutputs + fee);
      if (changeValue < networkEstimate.txDustThreshold &&
          changeValue > BigInt.zero) {
        throw AppException(
          message:
              'Error adding dust to the fee: changeValue: $changeValue, '
              'fee: $fee',
          code: ExceptionCode.unableToCreateTransaction,
        );
      }
    }
    // 5.1 If change is positive, add it to the outputs replacing the
    // placeholder
    if (changeValue > BigInt.zero) {
      outPuts.add(BitcoinOutput(address: spender, value: changeValue));
    }
    // 6 Assemble the transaction
    final builder = BitcoinTransactionBuilder(
      outPuts: outPuts,
      fee: fee,
      network: network,
      utxos: accountsUtxos,
      memo: memo,
      enableRBF: signalRbf,
    );
    final transaction = await builder.buildTransactionAsync((
      trDigest,
      utxo,
      publicKey,
      sigHash,
    ) async {
      if (utxo.utxo.isP2tr) {
        return senderPrivateKey.signBip340(trDigest, sighash: sigHash);
      }
      return senderPrivateKey.signECDSA(trDigest, sighash: sigHash);
    });

    final txId = transaction.txId();
    logger.logInfoMessage(name, 'createTransactionOrThrow: txId: $txId');
    signedTransaction = transaction.serialize();
    logger.logInfoMessage(
      name,
      'createTransactionOrThrow: signedTransaction: $signedTransaction',
    );
    if (signedTransaction.isEmpty) {
      throw AppException(code: ExceptionCode.unableToCreateTransaction);
    }
    return signedTransaction;
  }

  @override
  Future<({String address, List<int> pkAsBytes})> initializeWalletAndGetInfo({
    String? masterKey,
  }) async {
    if (masterKey == null) {
      throw AppException(
        message: 'master key is null',
        code: ExceptionCode.unableToDecodeWallet,
      );
    }
    final pk = await createSigningKey(masterKey: masterKey);
    return (
      address: spenderAddress(pk.getPublic()).toAddress(network),
      pkAsBytes: pk.toBytes(),
    );
  }

  @override
  Future<bool?> checkWalletIsFrozen({
    required String assetAddress,
    required String addressToCheck,
  }) async => false;

  /// Create a signing key for [appBlockchain]
  ///
  /// THROWS
  Future<ECPrivate> createSigningKey({required String masterKey}) async {
    _checkNetworkOrThrow();
    final mnemonic = await getSigningKey(masterKey);
    if (mnemonic.isEmpty) {
      throw AppException(code: ExceptionCode.unableToRetrieveMnemonic);
    }
    final keyGenerator = KeyGenerator(mnemonic: mnemonic);
    return switch (appBlockchain) {
      AppBlockchain.bitcoin => keyGenerator.generateForBitcoin(),
      AppBlockchain.litecoin => keyGenerator.generateForLitecoin(),
      _ => throw AppBlockchainIsNotSupportedException(appBlockchain.toString()),
    };
  }

  /// Wallet address of the account: Taproot for Bitcoin, native SegWit for
  /// Litecoin (bitcoin_base does not support Taproot for Litecoin)
  ///
  /// THROWS
  BitcoinBaseAddress spenderAddress(ECPublic publicKey) =>
      switch (appBlockchain) {
        AppBlockchain.bitcoin => publicKey.toTaprootAddress(),
        AppBlockchain.litecoin => publicKey.toSegwitAddress(),
        _ => throw AppBlockchainIsNotSupportedException(
          appBlockchain.toString(),
        ),
      };

  /// A wrong network would derive the address and sign for another chain
  ///
  /// THROWS
  void _checkNetworkOrThrow() {
    if (!appBlockchain.isUtxo) {
      throw AppBlockchainIsNotSupportedException(appBlockchain.toString());
    }
    final isValid = switch (appBlockchain) {
      AppBlockchain.bitcoin => network is BitcoinNetwork,
      AppBlockchain.litecoin => network is LitecoinNetwork,
      // A UTXO chain without a network check yet
      _ => false,
    };
    if (!isValid) {
      throw AppIncorrectBlockchainException(
        appBlockchain.toString(),
        network.identifier,
      );
    }
  }

  /// Checks [params] and derives the sender: the only wallet address, it
  /// must be `params.from`. `recipient` - parsed `params.to`
  ///
  /// THROWS
  @protected
  Future<
    ({
      ECPrivate senderPrivateKey,
      ECPublic publicKey,
      BitcoinBaseAddress spender,
      String spenderAddress,
      BitcoinBaseAddress recipient,
    })
  >
  prepareSenderOrThrow({
    required TransferParamsBTC params,
    required String masterKey,
  }) async {
    if (params.appBlockchain != appBlockchain) {
      throw AppIncorrectBlockchainException(
        appBlockchain.toString(),
        params.appBlockchain.toString(),
      );
    }
    if (!params.amount.isPositive) {
      throw AppException(
        message:
            'unable to create transaction: amount is not '
            'valid: ${params.amount}',
        code: ExceptionCode.amountIsNotPositive,
      );
    }
    if (params.txIdToPumpFeeBTC != null && params.txIdToPumpFeeBTC!.isEmpty) {
      throw AppException(
        message: 'Invalid txId for transaction to bump fee',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }
    final senderPrivateKey = await createSigningKey(masterKey: masterKey);
    // No wallet types other than master (btc / ltc) are supported
    if (params.tokenWalletType != TokenWalletType.master) {
      throw AppException(
        message: '${params.tokenWalletType} is not supported',
        code: ExceptionCode.tokenIsNotSupported,
      );
    }
    logger.logInfoMessage(name, 'Creating $appBlockchain transaction');
    final recipient = _parseRecipientOrThrow(params.to);
    final publicKey = senderPrivateKey.getPublic();
    // Take ONLY the single wallet address (see [spenderAddress])
    final spender = spenderAddress(publicKey);
    final spenderAddressStr = spender.toAddress(network);
    // Check that we are working with the correct wallet
    if (params.from != spenderAddressStr) {
      throw AppException(
        message:
            'Address from asset: ${params.from}, address from '
            'account: $spenderAddressStr',
        code: ExceptionCode.unableToDecodeWallet,
      );
    }
    logger.logInfoMessage(name, 'Send from address: $spenderAddressStr');
    return (
      senderPrivateKey: senderPrivateKey,
      publicKey: publicKey,
      spender: spender,
      spenderAddress: spenderAddressStr,
      recipient: recipient,
    );
  }

  /// [utxos] of [spender] as inputs for the builder
  @protected
  List<UtxoWithAddress> toUtxosWithAddress({
    required List<AppUtxo> utxos,
    required BitcoinBaseAddress spender,
    required ECPublic publicKey,
  }) => utxos
      .map(
        (e) => UtxoWithAddress(
          utxo: BitcoinUtxo(
            txHash: e.txid,
            value: e.value,
            vout: e.vout,
            scriptType: spender.type,
            blockHeight: e.height,
          ),
          ownerDetails: UtxoAddressDetails(
            publicKey: publicKey.toHex(),
            address: spender,
          ),
        ),
      )
      .toList();

  /// Virtual size of the transaction with a change output of [spender]
  /// (a placeholder until the fee is known)
  ///
  /// RBF does not change the size: every input has a 4 byte sequence
  @protected
  int estimateVSize({
    required List<UtxoWithAddress> utxos,
    required List<BitcoinOutput> outputs,
    required BitcoinBaseAddress spender,
    String? memo,
  }) => BitcoinTransactionBuilder.estimateTransactionSize(
    utxos: utxos,
    outputs: [
      ...outputs,
      // Output for crediting change - currently a placeholder
      BitcoinOutput(address: spender, value: BigInt.zero),
    ],
    network: network,
    // OP_RETURN
    memo: memo,
  );

  /// Recipient address of [network]
  ///
  /// bitcoin_base throws its own exception for an address of another network
  /// or of an unsupported type (e.g. Litecoin Taproot ltc1p...), so we convert
  /// it to an exception with a code
  ///
  /// THROWS
  BitcoinBaseAddress _parseRecipientOrThrow(String address) {
    try {
      return BitcoinNetworkAddress.parse(
        address: address,
        network: network,
      ).baseAddress;
    } on Exception catch (e) {
      throw AppException(
        message: 'Invalid $appBlockchain recipient address $address: $e',
        code: ExceptionCode.unableToCreateTransaction,
      );
    }
  }
}
