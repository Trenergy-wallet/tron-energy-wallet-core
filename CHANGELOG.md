## 7.0.0

### Breaking

- `AppDioException`, `AppBackendException`, `AppRawException`, `IncorrectPinCodeException` and
  `ExceptionCode.fromDioException` are removed: the core does not throw them, they moved to the
  app. Exception codes are unchanged
- `dio` is no longer a dependency

## 6.1.1

### Fixed

- `TransactionsServiceLTCImpl`: the next transfer failed with `sumOfUtxo is zero` for up to a
  minute after a new block

### Changed

- `TransactionsServiceLTCImpl` picks inputs as Litecoin Core does, from `fetchUtxosV1(confirmed:
  false)` only: confirmed outputs and unconfirmed ones of own transactions

## 6.1.0

`TransactionsServiceTronImpl.createTransaction` builds TRX and TRC20 transfers locally. Before, the
contract came from the node (`wallet/createtransaction`, `wallet/triggerconstantcontract`) and was
signed without a check: a node could swap the recipient, the amount or the token

### Changed

- The contract (`TransferContract`, `TriggerSmartContract` with `transfer(to, amount)`) is built
  from `TransferParamsTRON`, byte for byte as the node builds it. The node only gives the latest
  block header (`wallet/getblock`, `detail: false`): `ref_block_bytes` and `ref_block_hash` come
  from its `blockID`
- `expiration` is the latest block time + 10 minutes. Before, it was the `timestamp` the node set
  when building the transaction (its clock) + 10 minutes: on a node in sync they differ by seconds
- `timestamp` is the device time: two equal transfers on the same block get different txIDs
- TRC20 is still dry run with `wallet/triggerconstantcontract` before the block request, a failure
  is `AppRpcException` with the node message and nothing else is requested. The transaction of the
  node is not used
- TRX transfers are no longer validated by the node when created: an error (not enough TRX, the
  same address) comes from the broadcast
- Memo and the format of the result are unchanged

### Added

- `TransferParamsTRON.feeLimitSun` — fee limit of a token transfer, `defaultFeeLimitSun` 100 TRX
  as before. A TRX transfer has no fee limit, the field is ignored
- `TransferParamsTRON.timestamp` (`@visibleForTesting`) — time of the transaction, null - now
- Unit tests of TRON transfers with Nile testnet node responses

## 6.0.0

Litecoin Core rejects replacements by default (`-mempoolreplacement` is off): a transaction spending
the input of a pending one is `txn-mempool-conflict`. In 5.x the second Litecoin transfer before the
first was confirmed was built as an RBF replacement of it and never reached the mempool

### Added

- `TransactionsServiceLTCImpl` (`SingingKeyCreatorLTC`): Litecoin without RBF. Inputs are the
  confirmed outputs not spent by a pending transaction (v2 `confirmed=true` that are also in the
  mempool aware v1 `confirmed=false`) and the outputs of own pending transactions (every input is
  ours): the next transfer spends the unconfirmed change. Unconfirmed outputs of foreign transactions
  are not spent. Inputs do not signal RBF, `txIdToPumpFeeBTC` is `unableToCreateTransaction`
- `UtxoSigningKeyCreator`: the common part of the Bitcoin and Litecoin services (keys, wallet
  address, fee, change, dust, building and signing, `initializeWalletAndGetInfo`), with the helpers
  `prepareSenderOrThrow`, `toUtxosWithAddress`, `estimateVSize`. Implements
  `TransactionsService<TransferParamsBTC>`
- `PreparedUtxoTransaction` (the record of `prepareTransactionAndCalculateSize`) and
  `UtxoEstimateFee` (the `estimateFee` callback)
- `Vin.vout`
- `BTCNodeRepo.fetchUtxosV1` / `fetchUtxosV2` document what the services expect from the
  `confirmed` filter

### Fixed

- A pending transaction without the `rbf` field failed to parse: Blockbook omits `false`
  (omitempty). Without the field it is derived as Blockbook does: an unconfirmed transaction with
  an input with sequence below `0xfffffffe` (BIP-125). For Bitcoin an incoming unconfirmed non-RBF
  transfer no longer blocks sending
- An input without `sequence` (0, omitted by Blockbook) failed to parse, now it is 0
- `convertMessageForOpReturn` cut a message longer than 80 bytes in the middle of a multibyte
  character: it became U+FFFD (3 bytes) and the OP_RETURN payload grew to 82 bytes, over the default
  relay limit (Litecoin Core, older Bitcoin Core). Now the message is truncated on a character
  boundary and encodes to at most 80 bytes
- Example `LTCNodeRepoImpl` (litecoinspace.org): `fetchUtxosV1(confirmed: false)` returned only
  unconfirmed outputs, now all of them, as Blockbook

### Breaking changes

- `TransactionsServiceBTCImpl` is Bitcoin only: `appBlockchain` parameter removed, `network` is a
  `BitcoinNetwork`. Litecoin - `TransactionsServiceLTCImpl` with a `LitecoinNetwork`
- `SingingKeyCreatorBTC` is a mixin `on UtxoSigningKeyCreator` and contains only the Bitcoin
  preparation (RBF): apply both, `with UtxoSigningKeyCreator, SingingKeyCreatorBTC`, and provide
  `estimateFee`. Prefer calling `prepareTransactionAndCalculateSize` of the service instead of
  applying the mixins
- `Vin` requires `vout`
- The `estimateFee` callback (`UtxoEstimateFee`) takes `amount` as a `String`, decimal notation
  without an exponent (`BigRational.toDecimal`), instead of a `double`: a double loses precision
  and writes small amounts as `1e-7`
- `prepareTransactionAndCalculateSize` record field `pendingTransactions` renamed to
  `replacedTransactions`: these are only the replaced RBF transactions (empty for Litecoin)

### Migration

- Litecoin: `TransactionsServiceBTCImpl(appBlockchain: AppBlockchain.litecoin, ...)` ->
  `TransactionsServiceLTCImpl(...)`
- Bitcoin: drop `appBlockchain: AppBlockchain.bitcoin` from `TransactionsServiceBTCImpl`
- `estimateFee` callback: `required double amount` -> `required String amount`, send it to the
  backend as is
- Destructuring of `prepareTransactionAndCalculateSize`: `pendingTransactions: _` ->
  `replacedTransactions: _`
- Own `BTCNodeRepo` for Litecoin: `fetchUtxosV1(confirmed: false)` must return all unspent
  outputs with the mempool taken into account (confirmed and unconfirmed, without the ones spent
  by unconfirmed transactions), otherwise confirmed outputs are treated as spent
- Own size calculation `with SingingKeyCreatorBTC` -> the service's
  `prepareTransactionAndCalculateSize` (both services are `UtxoSigningKeyCreator`)

## 5.0.0

### Added

- Litecoin: `AppBlockchain.litecoin` (backend slug `litecoin`), served by `TransactionsServiceBTCImpl`
  with `appBlockchain: AppBlockchain.litecoin` and a `LitecoinNetwork`. Transactions are built,
  signed and RBF-handled the same way as Bitcoin ones, the node repository (`BTCNodeRepo`,
  Blockbook) is shared
- Litecoin wallet address is native SegWit P2WPKH (`ltc1q...`, BIP-84 `m/84'/2'/0'/0/0`):
  bitcoin_base does not support Taproot for Litecoin, so `ltc1p...` recipients are rejected
- `KeyGenerator.generateForLitecoin()`
- `AppBlockchain.isUtxo` — Bitcoin or Litecoin
- `SingingKeyCreatorBTC.spenderAddress()` — wallet address of the blockchain (Taproot / SegWit)
- Unit tests of `TransactionsServiceBTCImpl` for both blockchains, `KeyGenerator`,
  `AppBlockchain`, `TransferParamsBTC`, `TransactionBtcNode.onlyTransfersToOutputsOrThrow`
- Litecoin example `example/src/features/ltc`: `BTCNodeRepo` over a Blockbook node (NOWNodes
  mainnet and testnet, GetBlock mainnet) and over the mempool compatible API of litecoinspace.org
  (no API key)
- README: Bitcoin / Litecoin section with a Litecoin example
- Blockbook node access with an injected http client, as in the other networks:
  `BlockbookNodeRepo(rpc: BlockbookProvider(BlockbookHTTPProvider(...)))` is a ready `BTCNodeRepo`.
  `BlockbookHTTPProvider` takes `url`, `client` and `getAuthorization` (read on every request) and
  never closes the client. The app no longer has to implement `BTCNodeRepo` itself, a custom one
  (another API) is still accepted
- `BlockbookProvider` with `BlockbookRequestDetails` and the requests `BlockbookRequestUtxosV1`,
  `BlockbookRequestUtxosV2`, `BlockbookRequestTransaction` (`BlockbookRequest` is the base for own
  ones, with `queryParameters`, `requestMethod` and `body`): the provider / service / request split of blockchain_utils, as in bitcoin_base and
  on_chain. bitcoin_base has no Blockbook API, so these are ours
- `BlockbookNodeRepo` throws only `AppExceptionWithCode`: no response is `connectionTimeout`, an
  error status of the node is `rpcError`, a successful response that is not the model (not a JSON,
  another shape, a missing or malformed field) is `checkedFromJsonException`
- Addresses and transaction ids are percent-encoded in the Blockbook paths: a value from a node
  response can't lead the request to another path or add a query. Valid values go as is

### Changed

- An invalid recipient address (another network, unsupported type) is an `AppException` with
  `unableToCreateTransaction` instead of a bare bitcoin_base `DartBitcoinPluginException`
- `TransactionsServiceBTCImpl` / `SingingKeyCreatorBTC` check that `network` matches
  `appBlockchain` (`AppIncorrectBlockchainException`) before deriving a key
- `SingingKeyCreatorBTC.createSigningKey` / `spenderAddress` throw
  `AppBlockchainIsNotSupportedException` for a non UTXO blockchain instead of falling back to Bitcoin
- An output of a pending RBF transaction that can't be built for the network (e.g. `ltc1p...`) is
  an `AppException` with `unableToCreateTransaction` instead of a bare bitcoin_base exception

### Breaking changes

- `AppBlockchain.litecoin` added — exhaustive switches over `AppBlockchain` have to be updated
- `SingingKeyCreatorBTC.network` and `TransactionsServiceBTCImpl.network` are `BasedUtxoNetwork`
  (was `BitcoinNetwork`); overriding with `BitcoinNetwork` is still valid
- `prepareTransactionAndCalculateSize` record field `spender3Taproot: P2trAddress` renamed to
  `spender: BitcoinBaseAddress`
- `TransactionBtcNode.onlyTransfersToOutputsOrThrow` takes a `BasedUtxoNetwork`
- `BTCNodeRepo` methods and the `estimateFee` callback of `TransactionsServiceBTCImpl` return the
  value and throw on a failure instead of returning `Either<AppExceptionWithCode, T>`: the service
  only rethrew the left side. The exception reaches the caller of the service as is
- `ErrOrEstimateFee` typedef removed: nothing in the core returns it any more

### Migration

- Bitcoin callers need no changes: `appBlockchain` defaults to `AppBlockchain.bitcoin` both in
  `TransactionsServiceBTCImpl` and `TransferParamsBTC`
- Destructuring of `prepareTransactionAndCalculateSize`: `spender3Taproot: _` -> `spender: _`
- Own `BTCNodeRepo`: return the value instead of `Right(value)`, throw instead of `Left(error)`.
  Or drop it and pass `BlockbookNodeRepo`
- `estimateFee` callback: the same. A function that still returns an `Either` is adapted with
  `(await estimateFee(...)).fold((l) => throw l, (r) => r)`

## 4.0.0

### Changed

- **Breaking:** `TransactionsServiceTonImpl` takes the node provider from outside only: `rpc`
  is required. `apiTon`, `apiTonJrpc`, `testApiKey`, `getAuthToken` and `httpClient` are removed —
  build a `TonHTTPProvider` once with them (`getAuthorization` is a callback there) and pass
  `TonProvider(provider, provider.api)`. The service no longer creates a provider and an http client
  on every request, connections are reused
- **Breaking:** the same for TRON, Ethereum-compatible (incl. Optimism, Base) and Solana: `rpc`
  is required in `TransactionsServiceTronImpl` (renamed from `tronProvider`),
  `TransactionsServiceEthereumImpl` (and its Optimism / Base subclasses) and
  `TransactionsServiceSolanaImpl`. The node provider is named `rpc` in all network services. `apiTron`,
  `apiUri`, `getAuthToken` and `httpClient` are removed. Node http traffic is no longer logged by
  the service: `logger` still gets the service messages, but not the requests to the node - wrap
  the client into `LoggingHttpClient` when building the provider
- **Breaking:** `buildTransaction` / `buildERC20Transaction` (Ethereum) and `buildTransaction` /
  `buildSplTokenTransaction` (Solana) no longer take `rpc`: they use the provider of the service
- **Breaking:** `TronHTTPProvider`, `SolanaHTTPProvider`, `EthereumHTTPProvider` take
  `getAuthorization` (called on every request) instead of a stored `authToken`; for
  `EthereumHTTPProvider` it is a named parameter instead of the second positional one. It returns
  the whole `Authorization` value with its scheme (`Bearer …`, `DPoP …`), sent as is: the
  providers no longer add `Bearer`. Null or empty - no `Authorization` header. Migration:
  `authToken: token` → `getAuthorization: () => 'Bearer $token'`,
  `EthereumHTTPProvider(url, token)` →
  `EthereumHTTPProvider(url, getAuthorization: () => 'Bearer $token')`
- **Breaking:** `TransactionsServiceEthereumGasFreeImpl.httpClient` is required. It is shared by
  all permissionless sub-clients of all operations and never closed by the service - the owner
  closes it. Node / Pimlico traffic is no longer logged by the service, `logger` included: wrap
  the client into `LoggingHttpClient`
- `tr_ton_wallet_service` 2.0.0 (tag `v2.0.0`): `TonHTTPProvider` reads the whole
  `Authorization` value via `getAuthorization` on every request instead of keeping a token in the
  instance
- `EthereumHTTPProvider`: headers of the request override `Authorization` from `getAuthorization`, as
  in the TRON, Solana and TON providers (it was the other way round)

### Fixed

- Gasfree `createTransactionFromEstimate`: the paymaster call (`pm_getPaymasterData`) went
  without the `getHeaders` headers (`Authorization`)

## 3.2.1

### Fixed

- BTC RBF: improved fee calculation

## 3.2.0

### Added

- `ExceptionCode.insufficientBalanceToPayFee` (`E9`) — the amount fits, the fee on top of it
  does not. `insufficientBalance` (`E8`) now means only that the amount itself does not fit

### Changed

- Errors of the gasfree bundler / ERC-20 paymaster are `AppBundlerRpcException` instead of a bare
  `AppException`: it keeps the original `BundlerRpcError` (re-exported by the package) and exposes
  `aaCode`, `rpcCode`, `cannotChargeGas`. It extends `AppExceptionWithCode`, not `AppException` —
  `is AppException` checks on the caller side have to be widened
- A postOp revert (`AA50`/`AA51`, or the Solady `TransferFromFailed` selector `0x7939f424`) is
  `insufficientBalanceToPayFee`, not `rpcError`: the paymaster could not charge the gas fee.
  Deterministic for the current balance and gas price — do not retry it, every attempt costs a
  paid provider round

## 3.1.0

### Dependencies

- `blockchain_utils` `^6.0.0` -> `^7.1.0`. This forces the whole mrtnetwork stack to move in
  lockstep: `on_chain` `^8.1.0`, `bitcoin_base` `^7.3.0`, `ton_dart` `^2.3.0`. Intermediate
  combinations do not resolve
- `on_chain` switched from the git ref back to the published `^8.1.0` — the memo and
  `toEstimate` fixes we were carrying are released now
- `tr_ton_wallet_service` `v1.1.0` -> `v1.2.0`

### Added

- `AppBlockchain.isEvm` — marks EVM-compatible networks
- `TronHTTPProvider` now serves GET requests as well: `on_chain` 8.1.0 introduced GET endpoints
  for Tron, and the provider used to POST unconditionally
- `UnitsConverter.unitsToTokens` — smallest units to tokens, the reverse conversion

### Breaking changes

- `DecimalConverter` is now `UnitsConverter`, `toBigInt` is `tokenToUnits`, and the amount is
  taken as a `BigRational` instead of a `String`
- `EstimateFeeModel.fee` is a `BigRational` instead of a `double`: readers have to drop their
  `toBigRationalOrThrow` / `toDouble` conversions. `EstimateFeeModel.empty.fee` is
  `CoreConsts.invalidBigRational` now, so comparisons against `CoreConsts.invalidDoubleValue`
  no longer match
- HTTP providers moved to the new `blockchain_utils` service contract: they are now mixed in
  (`with EthereumServiceProvider` and so on) instead of implemented, `doRequest` lost its type
  parameter, `toUri`/`body()` became `encodeUrl`/`encodeBody`, and `toResponse` takes a named
  `statusCode`. Custom provider implementations have to be updated the same way
- The request timeout field is now called `requestTimeout` everywhere:
  `EthereumHTTPProvider.defaultTimeOut`, `SolanaHTTPProvider.defaultRequestTimeout` and
  `TronHTTPProvider.defaultRequestTimeout` are gone
- `TransactionsServiceEthereumImpl.supportedBlockchains` removed — use `AppBlockchain.isEvm`
- **TON testnet wallet addresses have changed.** `ton_dart` 2.3.0 split the old `TonChainId`
  into `TonWorkChain` and `TonChainId`; up to 2.2.0 `TonChainId.testnet` implied workchain `-1`,
  so testnet wallets were derived in the masterchain. They are now derived in the basechain on
  both networks. Mainnet addresses are unchanged. Stored testnet addresses have to be
  invalidated, and stale records cleaned on the backend
- **Bitcoin RBF transactions serialize differently, so their txids change.** `bitcoin_base` 7.2.0
  replaced the RBF nSequence `0x00000001` with the canonical `0xFFFFFFFD` and applies it to every
  input instead of the first one only. The previous value also imposed an unintended BIP68
  relative timelock of one block, which would have rejected any spend of an unconfirmed UTXO
- Address strings reaching the TON service are now validated strictly (`TonAddressParser`):
  a raw address with a wrong-length account hash used to be accepted since `blockchain_utils`
  7.1.0 and failed only after signing and broadcasting
- Anyone constructing `TonProvider` directly now passes the api type as a second positional
  argument: `TonProvider(service, service.api)`

## 3.0.0

### Added

- Gasfree transfers for EVM networks: `TransactionsServiceEthereumGasFreeImpl` (EIP-7702 +
  ERC-20 paymaster). Gas is paid in the token being sent, the sender needs no native coin.
  The service produces a ready `eth_sendUserOperation` JSON-RPC body for the backend to relay
- `TransferParamsGasFreeETH` and `GasfreeEstimate` — transfer params and a cacheable result of
  a precise operation estimation (a single paid provider round covers both the displayed fee
  and the final UserOperation)
- `LoggingHttpClient` — an http client wrapper that logs RPC requests and responses

### Breaking changes

- `FeeType.gasFree` added — exhaustive switches over `FeeType` have to be updated
- `Fees.feeForType` throws `ArgumentError` for `FeeType.gasFree`: the selector serves Bitcoin
  fees only, where gasfree is never applicable
- `TransactionsServiceEthereumImpl` and its subclasses (`TransactionsServiceBaseImpl`,
  `TransactionsServiceOptimismImpl`) throw on `FeeType.gasFree`, use
  `TransactionsServiceEthereumGasFreeImpl` instead
- The `logger` parameter of the transactions services no longer falls back to `InAppLogger`:
  when it is omitted, logging (including the RPC one) is disabled
- The dead `forceUpdateNonce` parameter has been removed

### Dependencies

- `permissionless` added

## 2.2.1

* EVM fixes

## 2.2.0

* Dependencies updated

## 2.1.1

* Default request timeout updated

## 2.1.0

### Added

- SOLANA network support

## 2.0.0

### Breaking changes

- Major refactoring and cleanup of the repository interfaces. The `createTransaction` method now
  accepts a `TransferParams` object instead of individual parameters
- Added corresponding `TransferParams` classes for all supported blockchains

## 1.7.0

### Added

- Base network support

## 1.6.2

- added fee buffer for EVM legacy transactions

## 1.6.1

- Arbitrum slug fix

## 1.6.0

### Added

- Optimism network support

## 1.5.0

### Added

- Polygon network support

## 1.4.0

### Added

- Arbitrum network support

### Breaking changes

- Removed `postTransaction` from `TransactionsService`
- Renamed public methods in `TransactionsService` to better reflect their contracts
- Removed `LocalRepository` dependency from `TransactionsService` constructor  
  New required parameters:
    - `getSigningKey`
    - `getAuthToken`

## 1.3.0

* [BREAKING] Amount is BigRational

## 1.2.1

* Dependency update

## 1.2.0

* NEW blockchain: BNB Smart Chain (BSC)

## 1.1.0

* NEW blockchain: Ethereum

## 1.0.7

* Btc dust calculations

## 1.0.5

* Https dependency migration

## 1.0.4

* Added Memo for TRON
* New fields in AppAsset: hold, availableBalance
* Example updated

## 1.0.2

* tr_ton_wallet_service and tr_logger dependencies updated

## 1.0.1

* Updated dependencies

## 1.0.0

* Initial Open Source release.
