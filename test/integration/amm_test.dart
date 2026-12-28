@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

/// A new pool without reserves. Its owner holds 1000 of each issued asset and
/// the only trustline for the pool shares.
typedef _Pool = ({
  KeyPair owner,
  AccountResponse ownerAccount,

  /// The ID in the hexadecimal form Horizon uses.
  String id,

  /// The ID in the "L..." form.
  String strKey,

  /// The transaction that created the pool with the trustline for its shares.
  TransactionResponse creation,
});

/// Creates the pool of two assets, of which [assetA] comes first in the order
/// of the network. [issuers] are the new issuers of those that are not XLM.
Future<_Pool> _createPool(
  Asset assetA,
  Asset assetB, {
  required List<KeyPair> issuers,
}) async {
  final owner = KeyPair.random();
  await fundAll(_sdk, [owner, ...issuers]);
  final ownerAccount = await _sdk.accounts.account(owner.accountId);
  await submit(
    _sdk,
    [
      for (final asset in [
        assetA,
        assetB,
      ].whereType<AssetTypeCreditAlphaNum>()) ...[
        ChangeTrustOperationBuilder(asset, '1000').build(),
        PaymentOperationBuilder(
          owner.accountId,
          asset,
          '1000',
        ).setSourceAccount(asset.issuerId).build(),
      ],
    ],
    source: ownerAccount,
    signers: [owner, ...issuers],
  );

  final creation = await submit(
    _sdk,
    [
      ChangeTrustOperationBuilder(
        AssetTypePoolShare(assetA: assetA, assetB: assetB),
        '5000',
      ).build(),
    ],
    source: ownerAccount,
    signers: [owner],
  );
  await readIngested(() => _sdk.transactions.transaction(creation.hash));
  final pools = await _sdk.liquidityPools
      .forReserveAssets(assetA, assetB)
      .execute();
  final id = pools.records.single.poolId;
  return (
    owner: owner,
    ownerAccount: ownerAccount,
    id: id,
    strKey: StrKey.encodeLiquidityPoolIdHex(id),
    creation: creation,
  );
}

Iterable<(String, Asset?)> _amounts(List<AssetAmount> amounts) =>
    amounts.map((amount) => (amount.amount, amount.asset));

void main() {
  test('a pool pays shares for a deposit and reserves for shares', () async {
    final coolIssuer = KeyPair.random();
    final sonesoIssuer = KeyPair.random();
    final cool = AssetTypeCreditAlphaNum4('COOL', coolIssuer.accountId);
    final soneso = AssetTypeCreditAlphaNum12('SONESO', sonesoIssuer.accountId);
    final pool = await _createPool(
      cool,
      soneso,
      issuers: [coolIssuer, sonesoIssuer],
    );
    final ownerId = pool.owner.accountId;

    final deposit = await submit(
      _sdk,
      [
        LiquidityPoolDepositOperationBuilder(
          liquidityPoolId: pool.strKey,
          maxAmountA: '100',
          maxAmountB: '400',
          minPrice: '0.2',
          maxPrice: '0.5',
        ).build(),
      ],
      source: pool.ownerAccount,
      signers: [pool.owner],
    );
    final withdrawal = await submit(
      _sdk,
      [
        LiquidityPoolWithdrawOperationBuilder(
          liquidityPoolId: pool.strKey,
          amount: '50',
          minAmountA: '20',
          minAmountB: '80',
        ).build(),
      ],
      source: pool.ownerAccount,
      signers: [pool.owner],
    );

    final byId = await readIngested(
      () => _sdk.liquidityPools.forPoolId(pool.id),
      ledgerOf: (pool) => pool.lastModifiedLedger,
      atLeast: withdrawal.ledger,
    );
    final byStrKey = await _sdk.liquidityPools.forPoolId(pool.strKey);
    for (final details in [byId, byStrKey]) {
      expect(details.poolId, pool.id);
      expect(details.type, 'constant_product');
      expect(details.fee, 30);
      expect(details.totalTrustlines, '1');
      // The first deposit gives the root of the product, 200 shares for 100 and
      // 400. The withdrawal of 50 shares takes a quarter of both reserves.
      expect(details.totalShares, '150.0000000');
      expect(
        details.reserves.map((reserve) => (reserve.amount, reserve.asset)),
        [('75.0000000', cool), ('300.0000000', soneso)],
      );
      expect(details.lastModifiedLedger, withdrawal.ledger);
      expect(details.lastModifiedTime, withdrawal.createdAt);
    }

    for (final query in [
      _sdk.liquidityPools.forReserveAssets(cool, soneso),
      _sdk.liquidityPools.forAccount(ownerId),
    ]) {
      final pools = await query.execute();
      expect(pools.records.map((pool) => pool.poolId), [pool.id]);
    }
    final owners = await _sdk.accounts.forLiquidityPool(pool.strKey).execute();
    final owner = owners.records.single;
    expect(owner.accountId, ownerId);
    final shares = owner.balances.singleWhere(
      (balance) => balance.assetType == Asset.TYPE_POOL_SHARE,
    );
    expect(shares.balance, '150.0000000');
    expect(shares.liquidityPoolId, pool.id);
    expect(shares.assetCode, isNull);
    expect(shares.assetIssuer, isNull);

    final transactions = await _sdk.transactions
        .forLiquidityPool(pool.strKey)
        .order(RequestBuilderOrder.ASC)
        .execute();
    expect(transactions.records.map((transaction) => transaction.hash), [
      pool.creation.hash,
      deposit.hash,
      withdrawal.hash,
    ]);

    final operations = await _sdk.operations
        .forLiquidityPool(pool.strKey)
        .order(RequestBuilderOrder.ASC)
        .execute();
    final [
      trust as ChangeTrustOperationResponse,
      deposited as LiquidityPoolDepositOperationResponse,
      withdrawn as LiquidityPoolWithdrawOperationResponse,
    ] = operations.records;
    expect(trust.trustor, ownerId);
    expect(trust.assetType, Asset.TYPE_POOL_SHARE);
    expect(trust.liquidityPoolId, pool.id);
    expect(trust.limit, '5000.0000000');
    final paidIn = [('100.0000000', cool), ('400.0000000', soneso)];
    expect(deposited.liquidityPoolId, pool.id);
    expect(_amounts(deposited.reservesMax), paidIn);
    expect(_amounts(deposited.reservesDeposited), paidIn);
    expect(deposited.minPrice, '0.2000000');
    expect((deposited.minPriceR.n, deposited.minPriceR.d), (1, 5));
    expect(deposited.maxPrice, '0.5000000');
    expect((deposited.maxPriceR.n, deposited.maxPriceR.d), (1, 2));
    expect(deposited.sharesReceived, '200.0000000');
    final paidOut = [('25.0000000', cool), ('100.0000000', soneso)];
    expect(withdrawn.liquidityPoolId, pool.id);
    expect(_amounts(withdrawn.reservesMin), [
      ('20.0000000', cool),
      ('80.0000000', soneso),
    ]);
    expect(_amounts(withdrawn.reservesReceived), paidOut);
    expect(withdrawn.shares, '50.0000000');

    final effects = await _sdk.effects
        .forLiquidityPool(pool.strKey)
        .order(RequestBuilderOrder.ASC)
        .execute();
    expect(effects.records.map((effect) => effect.type), [
      'trustline_created',
      'liquidity_pool_created',
      'liquidity_pool_deposited',
      'liquidity_pool_withdrew',
    ]);
    final [
      trustlineCreated as TrustlineCreatedEffectResponse,
      poolCreated as LiquidityPoolCreatedEffectResponse,
      poolDeposited as LiquidityPoolDepositedEffectResponse,
      poolWithdrew as LiquidityPoolWithdrewEffectResponse,
    ] = effects.records;
    expect(trustlineCreated.liquidityPoolId, pool.id);
    expect(poolCreated.liquidityPool.poolId, pool.id);
    expect(poolDeposited.liquidityPool.poolId, pool.id);
    expect(_amounts(poolDeposited.reservesDeposited), paidIn);
    expect(poolDeposited.sharesReceived, '200.0000000');
    expect(poolWithdrew.liquidityPool.poolId, pool.id);
    expect(_amounts(poolWithdrew.reservesReceived), paidOut);
    expect(poolWithdrew.sharesRedeemed, '50.0000000');
  });

  test('a path payment trades with a pool', () async {
    final issuer = KeyPair.random();
    final cool = AssetTypeCreditAlphaNum4('COOL', issuer.accountId);
    final pool = await _createPool(Asset.NATIVE, cool, issuers: [issuer]);
    final ownerId = pool.owner.accountId;
    await submit(
      _sdk,
      [
        LiquidityPoolDepositOperationBuilder(
          liquidityPoolId: pool.strKey,
          maxAmountA: '1000',
          maxAmountB: '1000',
          minPrice: '1',
          maxPrice: '1',
        ).build(),
      ],
      source: pool.ownerAccount,
      signers: [pool.owner],
    );
    final payment = await submit(
      _sdk,
      [
        PathPaymentStrictSendOperationBuilder(
          Asset.NATIVE,
          '10',
          ownerId,
          cool,
          '9',
        ).build(),
      ],
      source: pool.ownerAccount,
      signers: [pool.owner],
    );
    await readIngested(() => _sdk.transactions.transaction(payment.hash));

    // CAP-38 with a fee of 30 basis points, in stroops:
    // floor(9970 * 10^10 * 10^8 / (10^4 * 10^10 + 9970 * 10^8)) = 98715803
    const paidByPool = '9.8715803';
    const paidByOwner = '10.0000000';
    final byPool = await _sdk.liquidityPoolTrades
        .forPoolId(pool.strKey)
        .execute();
    final byFilter = await _sdk.trades.liquidityPoolId(pool.id).execute();
    expect(byFilter.records.single.id, byPool.records.single.id);
    for (final trade in [byPool.records.single, byFilter.records.single]) {
      expect(trade.tradeType, 'liquidity_pool');
      expect(trade.liquidityPoolFeeBp, 30);
      final base = (
        account: trade.baseAccount,
        poolId: trade.baseLiquidityPoolId,
        amount: trade.baseAmount,
        asset: trade.baseAsset,
      );
      final counter = (
        account: trade.counterAccount,
        poolId: trade.counterLiquidityPoolId,
        amount: trade.counterAmount,
        asset: trade.counterAsset,
      );
      // Horizon decides which side is the base. The pool is always the seller.
      final (seller, buyer) = trade.baseIsSeller
          ? (base, counter)
          : (counter, base);
      expect(seller, (
        account: null,
        poolId: pool.id,
        amount: paidByPool,
        asset: cool,
      ));
      expect(buyer, (
        account: ownerId,
        poolId: null,
        amount: paidByOwner,
        asset: Asset.NATIVE,
      ));
    }

    final effects = await _sdk.effects.forTransaction(payment.hash).execute();
    final trade = effects.records
        .whereType<LiquidityPoolTradeEffectResponse>()
        .single;
    expect(trade.liquidityPool.poolId, pool.id);
    expect((trade.sold.amount, trade.sold.asset), (paidByPool, cool));
    expect(
      (trade.bought.amount, trade.bought.asset),
      (paidByOwner, Asset.NATIVE),
    );
  });
}
