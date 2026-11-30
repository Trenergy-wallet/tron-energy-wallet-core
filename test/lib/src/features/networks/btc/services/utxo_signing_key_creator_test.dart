import 'package:bitcoin_base/bitcoin_base.dart';
import 'package:test/test.dart';
import 'package:tr_logger/tr_logger.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

import 'utxo_fakes.dart';

/// The common mixin applied by itself: the services fix the blockchain and
/// the network type, here any combination is possible
final class _Creator with UtxoSigningKeyCreator {
  _Creator(this.appBlockchain, this.network);

  @override
  final AppBlockchain appBlockchain;

  @override
  final BasedUtxoNetwork network;

  @override
  final String name = '_Creator';

  @override
  final TRLogger logger = InAppLogger();

  @override
  Future<String> Function(String masterKey) get getSigningKey =>
      (_) async => testMnemonic;

  @override
  BTCNodeRepo get btcNodeRepo => FakeNodeRepo();

  @override
  UtxoEstimateFee get estimateFee => testEstimateFee();

  @override
  bool get signalRbf => false;

  @override
  Future<PreparedUtxoTransaction> prepareTransactionAndCalculateSize({
    required TransferParamsBTC params,
    required String masterKey,
  }) => throw UnimplementedError();
}

void main() {
  final publicKey = ECPrivate.fromBytes(List.filled(32, 1)).getPublic();

  group('UtxoSigningKeyCreator.spenderAddress', () {
    test('bitcoin: Taproot, litecoin: native SegWit', () {
      expect(
        _Creator(
          AppBlockchain.bitcoin,
          BitcoinNetwork.mainnet,
        ).spenderAddress(publicKey),
        isA<P2trAddress>(),
      );
      expect(
        _Creator(
          AppBlockchain.litecoin,
          LitecoinNetwork.mainnet,
        ).spenderAddress(publicKey),
        isA<P2wpkhAddress>(),
      );
    });

    test('THROWS AppBlockchainIsNotSupportedException for non UTXO', () {
      expect(
        () => _Creator(
          AppBlockchain.ton,
          BitcoinNetwork.mainnet,
        ).spenderAddress(publicKey),
        throwsA(isA<AppBlockchainIsNotSupportedException>()),
      );
    });
  });

  group('UtxoSigningKeyCreator.createSigningKey', () {
    test('THROWS AppIncorrectBlockchainException on network mismatch', () {
      expect(
        _Creator(
          AppBlockchain.bitcoin,
          LitecoinNetwork.mainnet,
        ).createSigningKey(masterKey: ''),
        throwsA(isA<AppIncorrectBlockchainException>()),
      );
      expect(
        _Creator(
          AppBlockchain.litecoin,
          BitcoinNetwork.mainnet,
        ).createSigningKey(masterKey: ''),
        throwsA(isA<AppIncorrectBlockchainException>()),
      );
    });

    test('THROWS AppBlockchainIsNotSupportedException for non UTXO', () {
      expect(
        _Creator(
          AppBlockchain.ton,
          BitcoinNetwork.mainnet,
        ).createSigningKey(masterKey: ''),
        throwsA(isA<AppBlockchainIsNotSupportedException>()),
      );
    });
  });

  test('UtxoSigningKeyCreator.checkWalletIsFrozen: never frozen', () async {
    expect(
      await _Creator(
        AppBlockchain.litecoin,
        LitecoinNetwork.mainnet,
      ).checkWalletIsFrozen(assetAddress: '', addressToCheck: ''),
      isFalse,
    );
  });
}
