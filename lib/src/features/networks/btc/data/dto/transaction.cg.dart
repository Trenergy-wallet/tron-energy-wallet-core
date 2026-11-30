import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

part 'gen/transaction.cg.f.dart';
part 'gen/transaction.cg.g.dart';

/// BIP-125: an input with a lower sequence signals replaceability
const _bip125NonRbfSequence = 0xfffffffe;

/// A model for querying a node for transaction information.
@freezed
sealed class TransactionBtcNodeDto with _$TransactionBtcNodeDto {
  const factory TransactionBtcNodeDto({
    @JsonKey(name: 'txid') required String txId,
    // int? version,
    required List<VinDto> vin,
    required List<VoutDto> vout,
    @JsonKey(name: 'blockHeight') required int blockHeight,
    required int confirmations,
    // Blockbook omits false (omitempty)
    bool? rbf,
    required String fees,
    required int size,
    @JsonKey(name: 'vsize') required int vSize,
  }) = _TransactionBtcNodeDto;

  const TransactionBtcNodeDto._();

  /// fromJson
  factory TransactionBtcNodeDto.fromJson(Map<String, dynamic> json) =>
      _$TransactionBtcNodeDtoFromJson(json);

  /// TransactionBtcNodeDto => TransactionBtcNode
  TransactionBtcNode toDomainOrThrow() {
    final vins = vin.map((e) => e.toDomainOrThrow()).toList();
    return TransactionBtcNode(
      txId: txId,
      vin: vins,
      vout: vout.map((e) => e.toDomainOrThrow()).toList(),
      blockHeight: blockHeight,
      confirmations: confirmations,
      fees: int.parse(fees),
      // Without the field derive it the same way Blockbook does: only for an
      // unconfirmed transaction
      rbf:
          rbf ??
          (confirmations == 0 &&
              vins.any((v) => v.sequence < _bip125NonRbfSequence)),
      size: size,
      vSize: vSize,
    );
  }
}

/// DTO Vin
@freezed
sealed class VinDto with _$VinDto {
  /// DTO Vin
  const factory VinDto({
    @JsonKey(name: 'txid') String? txId,
    // Blockbook omits 0 (omitempty), as for sequence
    int? vout,
    int? sequence,
    int? n,
    List<String>? addresses,
    @JsonKey(name: 'isAddress') bool? isAddress,
    String? value,
  }) = _VinDto;

  const VinDto._();

  ///
  factory VinDto.fromJson(Map<String, dynamic> json) => _$VinDtoFromJson(json);

  /// VinDto => Vin
  Vin toDomainOrThrow() {
    return Vin(
      valueInSatoshi: int.parse(value!),
      n: n ?? CoreConsts.invalidIntValue,
      addresses: addresses!,
      isAddress: isAddress!,
      txId: txId!,
      vout: vout ?? 0,
      sequence: sequence ?? 0,
    );
  }
}

/// DTO Vout
@freezed
sealed class VoutDto with _$VoutDto {
  /// DTO Vout
  const factory VoutDto({
    /// DTO Vin
    String? value,
    int? n,
    String? hex,
    List<String>? addresses,
    @JsonKey(name: 'isAddress') bool? isAddress,
  }) = _VoutDto;

  const VoutDto._();

  /// fromJson
  factory VoutDto.fromJson(Map<String, dynamic> json) =>
      _$VoutDtoFromJson(json);

  /// VoutDto => Vout
  Vout toDomainOrThrow() {
    return Vout(
      valueInSatoshi: int.parse(value!),
      n: n ?? CoreConsts.invalidIntValue,
      hex: hex!,
      addresses: addresses!,
      isAddress: isAddress!,
    );
  }
}
