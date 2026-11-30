import 'package:test/test.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

const _address = 'ltc1qjmxnz78nmc8nq77wuxh25n2es7rzm5c2rkk4wh';

/// Blockbook `/api/v2/tx/<txid>`: false and 0 are omitted (omitempty)
Map<String, dynamic> _txJson({
  bool? rbf,
  List<int?> sequences = const [0xffffffff],
  int? vout,
  int confirmations = 0,
}) => {
  'txid': 'bb' * 32,
  'vin': [
    for (final (n, sequence) in sequences.indexed)
      {
        'txid': 'aa' * 32,
        'vout': ?vout,
        'sequence': ?sequence,
        'n': n,
        'addresses': [_address],
        'isAddress': true,
        'value': '100000',
      },
  ],
  'vout': [
    {
      'value': '99000',
      'n': 0,
      'hex': '0014',
      'addresses': [_address],
      'isAddress': true,
    },
  ],
  'blockHeight': -1,
  'confirmations': confirmations,
  'rbf': ?rbf,
  'fees': '1000',
  'size': 222,
  'vsize': 141,
};

TransactionBtcNode _parse(Map<String, dynamic> json) =>
    TransactionBtcNodeDto.fromJson(json).toDomainOrThrow();

void main() {
  group('TransactionBtcNodeDto.toDomainOrThrow rbf', () {
    test('as is when present', () {
      expect(_parse(_txJson(rbf: true)).rbf, isTrue);
      expect(_parse(_txJson(rbf: false)).rbf, isFalse);
    });

    test('without the field: no input signals BIP-125 - false', () {
      expect(_parse(_txJson(sequences: [0xffffffff, 0xfffffffe])).rbf, isFalse);
    });

    test('without the field: an input signals BIP-125 - true', () {
      expect(_parse(_txJson(sequences: [0xffffffff, 0xfffffffd])).rbf, isTrue);
    });

    test('without the field: confirmed one is never RBF', () {
      // Blockbook sets the field only for unconfirmed transactions
      expect(
        _parse(_txJson(sequences: [0xfffffffd], confirmations: 1)).rbf,
        isFalse,
      );
    });
  });

  group('VinDto.toDomainOrThrow', () {
    test('sequence and vout as is', () {
      final vin = _parse(_txJson(sequences: [0xfffffffd], vout: 3)).vin.single;
      expect(vin.sequence, 0xfffffffd);
      expect(vin.vout, 3);
    });

    test('omitted sequence is 0, it signals RBF', () {
      final tx = _parse(_txJson(sequences: [null]));
      expect(tx.vin.single.sequence, 0);
      expect(tx.rbf, isTrue);
    });

    test('omitted vout is 0', () {
      expect(_parse(_txJson()).vin.single.vout, 0);
    });
  });
}
