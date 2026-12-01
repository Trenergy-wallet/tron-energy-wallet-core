import 'package:meta/meta.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

/// TransferParamsTRON
class TransferParamsTRON extends TransferParams {
  /// TransferParamsTRON
  ///
  /// [to] - address to send to
  /// [amount] - number of coins to send
  /// [message] - optional message to add to the transaction
  const TransferParamsTRON({
    required super.to,
    required super.from,
    required super.amount,
    required super.tokenWalletType,
    required this.tokenDecimal,
    required this.tokenContractAddress,
    super.message,
    this.feeLimitSun = defaultFeeLimitSun,
    @visibleForTesting this.timestamp,
  }) : super(appBlockchain: AppBlockchain.tron);

  /// Default [feeLimitSun]: 100 TRX
  static const int defaultFeeLimitSun = 100000000;

  /// Token decimal
  final int tokenDecimal;

  /// Token contract
  final String? tokenContractAddress;

  /// Fee limit of a token transfer in SUN: the most TRX its energy may burn.
  /// A TRX transfer has no fee limit, the field is ignored
  final int feeLimitSun;

  /// Time of the transaction, null - now
  final DateTime? timestamp;
}
