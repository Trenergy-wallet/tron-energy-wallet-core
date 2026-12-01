import 'dart:convert';

import 'package:blockchain_utils/crypto/quick_crypto.dart';
import 'package:blockchain_utils/utils/utils.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:on_chain/tron/tron.dart';
import 'package:test/test.dart';
import 'package:tron_energy_wallet_core/tron_energy_wallet_core.dart';

import 'tron_node_fixtures.dart';

const _url = 'https://node.example/trx';
const _from = 'TP8KmXDvKVYg5WVTTyqaNT61Htguw2NJBs';
const _to = 'TNPeeaaFB7K9cmo4uQpcU32zGK8G1NYqeL';
const _usdtNile = 'TXYZopYRdj2D9XRtbG411XZZ3kM5VkAeBf';

/// Time of the transaction on the device
final _now = DateTime.fromMillisecondsSinceEpoch(1796049600123);

/// Key that signs in the tests
final _pk = TronPrivateKey.fromBytes(List<int>.filled(32, 1));

/// Node: answers getblock and triggerconstantcontract, keeps the requests
class _Node {
  _Node({
    this.block = nileLatestBlock,
    this.dryRun = nileTrc20DryRunOk,
  });

  final String block;
  final String dryRun;

  final requests = <http.Request>[];

  /// Paths of the requests
  List<String> get paths => [for (final r in requests) r.url.path];

  late final client = MockClient((request) async {
    requests.add(request);
    return switch (request.url.path) {
      '/trx/wallet/getblock' => http.Response(block, 200),
      '/trx/wallet/triggerconstantcontract' => http.Response(dryRun, 200),
      _ => http.Response('unexpected ${request.url.path}', 404),
    };
  });
}

TransactionsServiceTronImpl _service({
  required http.Client client,
  String? Function()? getAuthorization,
  TronPrivateKey? key,
}) => TransactionsServiceTronImpl(
  getSigningKey: (_) async => key,
  rpc: TronProvider(
    TronHTTPProvider(
      url: _url,
      client: client,
      getAuthorization: getAuthorization,
    ),
  ),
);

TransferParamsTRON _trx(
  BigRational amount, {
  String? message,
  DateTime? timestamp,
  int feeLimitSun = TransferParamsTRON.defaultFeeLimitSun,
}) => TransferParamsTRON(
  to: _to,
  from: _from,
  amount: amount,
  tokenWalletType: TokenWalletType.master,
  tokenDecimal: 6,
  tokenContractAddress: null,
  message: message,
  feeLimitSun: feeLimitSun,
  timestamp: timestamp ?? _now,
);

TransferParamsTRON _usdt(
  BigRational amount, {
  String? contract = _usdtNile,
  int feeLimitSun = TransferParamsTRON.defaultFeeLimitSun,
}) => TransferParamsTRON(
  to: _to,
  from: _from,
  amount: amount,
  tokenWalletType: TokenWalletType.stable,
  tokenDecimal: 6,
  tokenContractAddress: contract,
  feeLimitSun: feeLimitSun,
  timestamp: _now,
);

/// Signed transaction from the service
Transaction _decode(String signed) {
  final json = jsonDecode(signed) as Map<String, dynamic>;
  final rawHex = json['raw_data_hex'] as String;
  // txID - the hash of exactly the bytes that are signed
  expect(
    json['txID'],
    BytesUtils.toHexString(
      QuickCrypto.sha256Hash(BytesUtils.fromHexString(rawHex)),
    ),
  );
  final raw = TransactionRaw.deserialize(BytesUtils.fromHexString(rawHex));
  final signature = (json['signature'] as List).cast<String>();
  return Transaction(
    rawData: raw,
    signature: [for (final s in signature) BytesUtils.fromHexString(s)],
  );
}

/// The contract bytes the node built for the same transfer
List<int> _nodeContract(String rawDataHex) => TransactionRaw.deserialize(
  BytesUtils.fromHexString(rawDataHex),
).contract.single.toBuffer();

Matcher _appException(ExceptionCode code) =>
    throwsA(isA<AppException>().having((e) => e.code, 'code', code));

Matcher _rpcException(String message) => throwsA(
  isA<AppRpcException>().having((e) => e.message, 'message', message),
);

void main() {
  group('TransactionsServiceTronImpl', () {
    test('requests go through the injected provider with the current '
        'token', () async {
      final requests = <http.Request>[];
      final service = _service(
        client: MockClient((request) async {
          requests.add(request);
          throw http.ClientException('down');
        }),
        getAuthorization: () => 'Bearer token',
      );

      await expectLater(
        service.createTransaction(params: _trx(BigRational.one), masterKey: ''),
        throwsA(isA<http.ClientException>()),
      );

      expect(requests.single.url.toString(), startsWith(_url));
      expect(requests.single.headers['Authorization'], 'Bearer token');
    });

    group('TRX', () {
      test('built locally: the node only gives the latest block', () async {
        final node = _Node();
        final signed =
            await _service(
              client: node.client,
              key: _pk,
            ).createTransaction(
              params: _trx(BigRational.parseDecimal('1.5')),
              masterKey: '',
            );

        expect(node.paths, ['/trx/wallet/getblock']);
        expect(
          jsonDecode(node.requests.single.body),
          {'id_or_num': '', 'detail': false},
        );

        final tx = _decode(signed);
        final raw = tx.rawData;
        // Block 0x045c752d, blockID 00000000045c752d 4fd6e67e1835d612 ...
        expect(BytesUtils.toHexString(raw.refBlockBytes), '752d');
        expect(BytesUtils.toHexString(raw.refBlockHash), '4fd6e67e1835d612');
        // 10 minutes from the block time
        expect(raw.expiration, BigInt.from(1796049567000 + 600000));
        expect(raw.timestamp, BigInt.from(_now.millisecondsSinceEpoch));
        expect(raw.feeLimit, isNull);
        expect(raw.data, isNull);

        final contract = raw.contract.single;
        expect(contract.type, TransactionContractType.transferContract);
        final transfer = contract.parameter.value as TransferContract;
        expect(transfer.ownerAddress.toAddress(), _from);
        expect(transfer.toAddress.toAddress(), _to);
        expect(transfer.amount, BigInt.from(1500000));
        // Byte for byte as the node builds it (wallet/createtransaction)
        expect(contract.toBuffer(), _nodeContract(nileTrxRawDataHex));

        // Exactly the returned bytes are signed
        expect(tx.signature.single, _pk.sign(raw.toBuffer()));
      });

      test('no fee limit even if the params have one', () async {
        final signed =
            await _service(
              client: _Node().client,
              key: _pk,
            ).createTransaction(
              params: _trx(BigRational.one, feeLimitSun: 30000000),
              masterKey: '',
            );

        expect(_decode(signed).rawData.feeLimit, isNull);
      });

      test('timestamp is now without one in the params', () async {
        final before = DateTime.now().millisecondsSinceEpoch;
        final signed = await _service(client: _Node().client, key: _pk)
            .createTransaction(
              params: TransferParamsTRON(
                to: _to,
                from: _from,
                amount: BigRational.one,
                tokenWalletType: TokenWalletType.master,
                tokenDecimal: 6,
                tokenContractAddress: null,
              ),
              masterKey: '',
            );
        final after = DateTime.now().millisecondsSinceEpoch;

        expect(
          _decode(signed).rawData.timestamp.toInt(),
          inInclusiveRange(before, after),
        );
      });

      test('memo goes to data', () async {
        final signed =
            await _service(
              client: _Node().client,
              key: _pk,
            ).createTransaction(
              params: _trx(BigRational.one, message: 'invoice 42'),
              masterKey: '',
            );

        expect(utf8.decode(_decode(signed).rawData.data!), 'invoice 42');
      });

      test('equal transfers at different times get different txID', () async {
        final service = _service(client: _Node().client, key: _pk);

        final first = await service.createTransaction(
          params: _trx(BigRational.one),
          masterKey: '',
        );
        final second = await service.createTransaction(
          params: _trx(
            BigRational.one,
            timestamp: _now.add(const Duration(milliseconds: 1)),
          ),
          masterKey: '',
        );

        expect(
          _decode(first).rawData.txID,
          isNot(_decode(second).rawData.txID),
        );
      });
    });

    group('TRC20', () {
      test('built locally, the node dry runs it', () async {
        final node = _Node();
        final signed = await _service(
          client: node.client,
          key: _pk,
        ).createTransaction(params: _usdt(BigRational.one), masterKey: '');

        expect(
          node.paths,
          ['/trx/wallet/triggerconstantcontract', '/trx/wallet/getblock'],
        );

        final raw = _decode(signed).rawData;
        expect(BytesUtils.toHexString(raw.refBlockBytes), '752d');
        expect(BytesUtils.toHexString(raw.refBlockHash), '4fd6e67e1835d612');
        expect(raw.expiration, BigInt.from(1796049567000 + 600000));
        expect(raw.feeLimit, BigInt.from(100000000));

        final contract = raw.contract.single;
        expect(contract.type, TransactionContractType.triggerSmartContract);
        final trigger = contract.parameter.value as TriggerSmartContract;
        expect(trigger.ownerAddress.toAddress(), _from);
        expect(trigger.contractAddress.toAddress(), _usdtNile);
        expect(trigger.callValue, isNull);
        // transfer(TNPe…, 1 000 000)
        expect(
          BytesUtils.toHexString(trigger.data!),
          'a9059cbb'
          '0000000000000000000000008840e6c55b9ada326d211d818c34a994aeced808'
          '00000000000000000000000000000000000000000000000000000000000f4240',
        );
        // Byte for byte as the node builds it
        expect(contract.toBuffer(), _nodeContract(nileTrc20RawDataHex));

        // The dry run is the same call
        final dryRun =
            jsonDecode(
                  node.requests
                      .firstWhere(
                        (r) => r.url.path.endsWith('triggerconstantcontract'),
                      )
                      .body,
                )
                as Map<String, dynamic>;
        expect(dryRun['owner_address'], _from);
        expect(dryRun['contract_address'], _usdtNile);
        expect(dryRun['data'], BytesUtils.toHexString(trigger.data!));
      });

      test('the transaction of the node is not signed', () async {
        // The node offers a transfer to someone else
        final node = _Node(
          dryRun: nileTrc20DryRunOk.replaceAll(
            '8840e6c55b9ada326d211d818c34a994aeced808',
            '1111111111111111111111111111111111111111',
          ),
        );
        final signed = await _service(
          client: node.client,
          key: _pk,
        ).createTransaction(params: _usdt(BigRational.one), masterKey: '');

        final trigger =
            _decode(signed).rawData.contract.single.parameter.value
                as TriggerSmartContract;
        expect(
          BytesUtils.toHexString(trigger.data!),
          contains('8840e6c55b9ada326d211d818c34a994aeced808'),
        );
      });

      test('THROWS AppRpcException when the dry run reverts, no block '
          'request, no signing', () async {
        var keyRequested = false;
        final node = _Node(dryRun: nileTrc20DryRunRevert);
        final service = TransactionsServiceTronImpl(
          getSigningKey: (_) async {
            keyRequested = true;
            return _pk;
          },
          rpc: TronProvider(TronHTTPProvider(url: _url, client: node.client)),
        );

        await expectLater(
          service.createTransaction(
            params: _usdt(BigRational.one),
            masterKey: '',
          ),
          _rpcException('REVERT opcode executed'),
        );
        expect(node.paths, ['/trx/wallet/triggerconstantcontract']);
        expect(keyRequested, isFalse);
      });

      test('THROWS AppRpcException when the dry run fails without a '
          'message', () async {
        await expectLater(
          _service(
            client: _Node(
              dryRun: nileTrc20DryRunRevert.replaceFirst(
                ',"message":"REVERT opcode executed"',
                '',
              ),
            ).client,
            key: _pk,
          ).createTransaction(params: _usdt(BigRational.one), masterKey: ''),
          _rpcException('trc20 transfer dry run failed'),
        );
      });

      for (final feeLimitSun in [0, -1]) {
        test('THROWS unableToCreateTransaction for fee limit $feeLimitSun, '
            'no requests', () async {
          final node = _Node();

          await expectLater(
            _service(client: node.client, key: _pk).createTransaction(
              params: _usdt(BigRational.one, feeLimitSun: feeLimitSun),
              masterKey: '',
            ),
            _appException(ExceptionCode.unableToCreateTransaction),
          );
          expect(node.requests, isEmpty);
        });
      }

      test('fee limit from the params', () async {
        final signed =
            await _service(
              client: _Node().client,
              key: _pk,
            ).createTransaction(
              params: _usdt(BigRational.one, feeLimitSun: 30000000),
              masterKey: '',
            );

        expect(_decode(signed).rawData.feeLimit, BigInt.from(30000000));
      });

      test('THROWS unableToCreateTransaction without a token contract, '
          'no requests', () async {
        final node = _Node();

        await expectLater(
          _service(client: node.client, key: _pk).createTransaction(
            params: _usdt(BigRational.one, contract: null),
            masterKey: '',
          ),
          _appException(ExceptionCode.unableToCreateTransaction),
        );
        expect(node.requests, isEmpty);
      });
    });

    group('latest block', () {
      for (final (name, block) in [
        ('no blockID', '{"block_header":{"raw_data":{"timestamp":1}}}'),
        (
          'short blockID',
          '{"blockID":"00000000045c752d","block_header":'
              '{"raw_data":{"timestamp":1}}}',
        ),
        (
          'blockID is not hex',
          '{"blockID":"${'z' * 64}","block_header":'
              '{"raw_data":{"timestamp":1}}}',
        ),
        ('no block_header', '{"blockID":"${'0' * 64}"}'),
        (
          'raw_data is not an object',
          '{"blockID":"${'0' * 64}","block_header":{"raw_data":"x"}}',
        ),
        (
          'timestamp is not a number',
          '{"blockID":"${'0' * 64}","block_header":'
              '{"raw_data":{"timestamp":"x"}}}',
        ),
        (
          'no timestamp',
          '{"blockID":"${'0' * 64}","block_header":{"raw_data":{}}}',
        ),
        ('empty answer', '{}'),
      ]) {
        test('THROWS AppRpcException: $name', () async {
          await expectLater(
            _service(
              client: _Node(block: block).client,
              key: _pk,
            ).createTransaction(params: _trx(BigRational.one), masterKey: ''),
            _rpcException('tron node returned no latest block'),
          );
        });
      }
    });

    test('THROWS amountIsNotPositive for a zero amount', () async {
      final node = _Node();

      await expectLater(
        _service(
          client: node.client,
        ).createTransaction(params: _trx(BigRational.zero), masterKey: ''),
        _appException(ExceptionCode.amountIsNotPositive),
      );
      expect(node.requests, isEmpty);
    });

    test('THROWS noPrivateKeySaved without a saved key', () async {
      await expectLater(
        _service(
          client: _Node().client,
        ).createTransaction(params: _trx(BigRational.one), masterKey: ''),
        _appException(ExceptionCode.noPrivateKeySaved),
      );
    });
  });
}
