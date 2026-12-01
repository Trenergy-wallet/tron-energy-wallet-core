import 'dart:async';
import 'dart:convert';

import 'package:blockchain_utils/utils/utils.dart';
import 'package:on_chain/solidity/contract/contract_abi.dart';
import 'package:on_chain/tron/tron.dart';
import 'package:tr_logger/tr_logger.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// Transactions Service
///
/// Provides services for creating and signing TRON transactions
class TransactionsServiceTronImpl
    implements TransactionsService<TransferParamsTRON> {
  /// Transactions Service
  ///
  /// Provides services for creating and signing TRON transactions
  TransactionsServiceTronImpl({
    required Future<TronPrivateKey?> Function(String masterKey) getSigningKey,
    required this.rpc,
    TRLogger? logger,
  }) : _getSigningKey = getSigningKey,
       _logger = logger;

  /// Blockchain of the service
  @override
  final AppBlockchain appBlockchain = AppBlockchain.tron;

  /// Node provider
  ///
  /// Long-lived, owned by the caller: the service never closes it. The
  /// `Authorization` header is not baked into it - [TronHTTPProvider] reads
  /// it via `getAuthorization` on every request
  final TronProvider rpc;

  /// Get Tron private key as String
  final Future<TronPrivateKey?> Function(String masterKey) _getSigningKey;

  static const String _name = 'TransactionsServiceTronImpl';

  /// Logger - null when the caller did not provide one (no logging)
  final TRLogger? _logger;

  /// Lifetime of a created transaction, from the latest block (tasks 790 and
  /// 800). The node default is 1 minute
  static const Duration _ttl = Duration(minutes: 10);

  /// Creates and signs a TRX or TRC20 transfer
  ///
  /// The transaction is built locally from [params]: the node only gives the
  /// reference block (and dry runs a TRC20 transfer). Its transaction is never
  /// signed, so a node can not swap the recipient, the amount or the token
  ///
  /// params.message = memo field. If you include a memo, keep at least 1 TRX in
  /// your account to safely cover the additional cost
  ///
  /// THROWS [AppException] [ExceptionCode.amountIsNotPositive],
  /// [ExceptionCode.unableToCreateTransaction] (no token contract, fee limit
  /// is not positive),
  /// [ExceptionCode.noPrivateKeySaved]; [AppRpcException] - no valid latest
  /// block or the TRC20 dry run failed
  @override
  Future<String> createTransaction({
    required TransferParamsTRON params,
    required String masterKey,
  }) async {
    if (!params.amount.isPositive) {
      throw AppException(
        message:
            'unable to create transaction: amount is not '
            'valid: ${params.amount}',
        code: ExceptionCode.amountIsNotPositive,
      );
    }
    final owner = TronAddress(params.from);
    final to = TronAddress(params.to);

    final isTrx = params.tokenWalletType.isMaster;
    final TronBaseContract contract;
    if (isTrx) {
      _logger?.logInfoMessage(_name, 'creating TRX transaction');
      contract = TransferContract(
        ownerAddress: owner,
        toAddress: to,
        amount: TronHelper.toSun(params.amount.toString()),
      );
    } else {
      _logger?.logInfoMessage(_name, 'creating non-TRX transaction');
      final tokenContractAddress = params.tokenContractAddress;
      if (tokenContractAddress == null) {
        throw AppException(
          message: 'no tokenContractAddress for non-TRX transaction',
          code: ExceptionCode.unableToCreateTransaction,
        );
      }
      if (params.feeLimitSun <= 0) {
        throw AppException(
          message: 'fee limit is not positive: ${params.feeLimitSun}',
          code: ExceptionCode.unableToCreateTransaction,
        );
      }
      final tokenContract = TronAddress(tokenContractAddress);
      final transferData = ContractABI.fromJson(trc20Abi)
          .functionFromName('transfer')
          .encode([
            to,
            UnitsConverter.tokenToUnits(
              amount: params.amount,
              decimals: params.tokenDecimal,
            ),
          ]);
      contract = TriggerSmartContract(
        ownerAddress: owner,
        contractAddress: tokenContract,
        data: transferData,
      );

      // Dry run on the node: a transfer that would revert (blacklisted
      // address, not enough tokens) fails here and not after the broadcast.
      // The transaction of the node is not used
      final dryRun = await rpc.request(
        TronRequestTriggerConstantContract(
          ownerAddress: owner,
          contractAddress: tokenContract,
          data: BytesUtils.toHexString(transferData),
        ),
      );
      _logger?.logInfoMessage(
        _name,
        'dry run: success ${dryRun.isSuccess}, energy ${dryRun.energyUsed}',
      );
      if (!dryRun.isSuccess) {
        throw AppRpcException(
          message: dryRun.error ?? 'trc20 transfer dry run failed',
        );
      }
    }

    // Reference block from blockID: its bytes 0-7 are the block number, the
    // rest is the hash of the header
    final block = await rpc.request(TronRequestGetBlock(idOrNum: ''));
    final blockId = switch (block['blockID']) {
      final String hex => BytesUtils.tryFromHexString(hex),
      _ => null,
    };
    final blockTime = switch (block['block_header']) {
      {'raw_data': {'timestamp': final Object time}} => BigintUtils.tryParse(
        time,
      ),
      _ => null,
    };
    if (blockId == null || blockId.length != 32 || blockTime == null) {
      throw AppRpcException(message: 'tron node returned no latest block');
    }

    final rawTr = TransactionRaw(
      refBlockBytes: blockId.sublist(6, 8),
      refBlockHash: blockId.sublist(8, 16),
      // From the block and not the device clock, which may be off
      expiration: blockTime + BigInt.from(_ttl.inMilliseconds),
      // Device time keeps txID unique: two equal transfers on the same block
      // would get one txID and the second one is rejected as a duplicate
      timestamp: BigInt.from(
        (params.timestamp ?? DateTime.now()).millisecondsSinceEpoch,
      ),
      contract: [
        TransactionContract(
          type: contract.contractType,
          parameter: Any(typeUrl: contract.typeURL, value: contract),
        ),
      ],
      data: params.message == null ? null : utf8.encode(params.message!),
      // - feeLimit is not set for TRX. See chat trenergy on 02.06.25
      feeLimit: isTrx ? null : BigInt.from(params.feeLimitSun),
    );

    return _signTransaction(rawTr: rawTr, masterKey: masterKey);
  }

  Future<String> _signTransaction({
    required TransactionRaw rawTr,
    required String masterKey,
  }) async {
    final pk = await _getSigningKey(masterKey);
    if (pk == null) {
      throw AppException(code: ExceptionCode.noPrivateKeySaved);
    }

    // Get transaaction digest and sign with private key
    final sign = pk.sign(rawTr.toBuffer());

    // Create transaction object and add raw data and signature to this
    final transaction = Transaction(rawData: rawTr, signature: [sign]);

    return json.encode(
      transaction.toJson(rawDataHex: true, txID: true, visible: true),
    );
  }

  @override
  Future<({String address, List<int> pkAsBytes})> initializeWalletAndGetInfo({
    required String masterKey,
  }) async {
    // For simplicity, we assume that we are always initialized on the TRON
    // network
    return (address: 'tron address', pkAsBytes: <int>[]);
  }

  @override
  Future<bool> checkWalletIsFrozen({
    required String assetAddress,
    required String addressToCheck,
  }) async => false;
}
