import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const account = 'GAB2CB576PHBBPQ5ODORRZ2LYCMWPZGWGCN2KDK7DXOIMZASKUY3QZ6Q';
const destination = 'GBMYYYOUQTENJ7DBSKCVRIOHINC2JJZVQX7B4WOQL4KNLRZEVK6TRNG7';
const issuer = 'GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN';
const poolId =
    'dd7b1ab831c273310ddbec6f97870aa83c2fbd78ce22aded37ecbf4f3380fac7';
const poolStrKey = 'LDOXWGVYGHBHGMIN3PWG7F4HBKUDYL55PDHCFLPNG7WL6TZTQD5MP4GN';

const usdJson = {
  'credit_alphanum4': {'asset_code': 'USD', 'issuer': issuer},
};

final usd = AssetTypeCreditAlphaNum4('USD', issuer);

/// The XDR-JSON of the body of [operation].
Object? bodyOf(Operation operation) =>
    operation.toOperationBody().toXdrJsonValue();

void main() {
  // documentation/sdk-usage.md, "Muxed Accounts"
  test('creates, parses and pays a muxed account', () {
    const muxedAccountId =
        'MAB2CB576PHBBPQ5ODORRZ2LYCMWPZGWGCN2KDK7DXOIMZASKUY3QAAAAAAAOW6NCXZIG';
    final id = BigInt.from(123456789);

    final muxedAccount = MuxedAccount(account, id);
    final parsed = MuxedAccount.fromAccountId(muxedAccountId)!;
    final paymentOp = PaymentOperationBuilder(
      muxedAccount.accountId,
      Asset.NATIVE,
      '100',
    ).build();

    expect(muxedAccount.accountId, muxedAccountId);
    expect(muxedAccount.id, id);
    expect(muxedAccount.ed25519AccountId, account);
    expect(parsed.accountId, muxedAccountId);
    expect(parsed.ed25519AccountId, account);
    expect(parsed.id, id);
    expect(bodyOf(paymentOp), {
      'payment': {
        'destination': muxedAccountId,
        'asset': 'native',
        'amount': '1000000000',
      },
    });
  });

  // documentation/sdk-usage.md, "Path Payment Operations"
  test('builds path payments', () {
    final path = [AssetTypeCreditAlphaNum4('EUR', issuer)];
    const pathJson = [
      {
        'credit_alphanum4': {'asset_code': 'EUR', 'issuer': issuer},
      },
    ];

    final strictSendOp = PathPaymentStrictSendOperationBuilder(
      Asset.NATIVE,
      '100',
      destination,
      usd,
      '19.5',
    ).setPath(path).build();
    final strictReceiveOp = PathPaymentStrictReceiveOperationBuilder(
      Asset.NATIVE,
      '512.25',
      destination,
      usd,
      '100',
    ).setPath(path).build();

    expect(bodyOf(strictSendOp), {
      'path_payment_strict_send': {
        'send_asset': 'native',
        'send_amount': '1000000000',
        'destination': destination,
        'dest_asset': usdJson,
        'dest_min': '195000000',
        'path': pathJson,
      },
    });
    expect(bodyOf(strictReceiveOp), {
      'path_payment_strict_receive': {
        'send_asset': 'native',
        'send_max': '5122500000',
        'destination': destination,
        'dest_asset': usdJson,
        'dest_amount': '1000000000',
        'path': pathJson,
      },
    });
  });

  // documentation/sdk-usage.md, "Merge Account"
  test('builds an account merge for the source or another account', () {
    final mergeOp = AccountMergeOperationBuilder(destination).build();
    final otherAccountMergeOp = AccountMergeOperationBuilder(
      destination,
    ).setSourceAccount(account).build();

    expect(mergeOp.toXdr().toXdrJsonValue(), {
      'source_account': null,
      'body': {'account_merge': destination},
    });
    expect(otherAccountMergeOp.toXdr().toXdrJsonValue(), {
      'source_account': account,
      'body': {'account_merge': destination},
    });
  });

  // documentation/sdk-usage.md, "Set Options": "Configure Multi-Sig
  // Thresholds", "Set Account Flags"
  test('sets thresholds and flags of an account', () {
    const unset = {
      'inflation_dest': null,
      'clear_flags': null,
      'set_flags': null,
      'master_weight': null,
      'low_threshold': null,
      'med_threshold': null,
      'high_threshold': null,
      'home_domain': null,
      'signer': null,
    };

    final setThresholdsOp = SetOptionsOperationBuilder()
        .setMasterKeyWeight(10)
        .setLowThreshold(10)
        .setMediumThreshold(20)
        .setHighThreshold(30)
        .build();
    final setFlagsOp = SetOptionsOperationBuilder().setSetFlags(1 | 2).build();
    final clearFlagsOp = SetOptionsOperationBuilder().setClearFlags(2).build();

    expect(bodyOf(setThresholdsOp), {
      'set_options': {
        ...unset,
        'master_weight': 10,
        'low_threshold': 10,
        'med_threshold': 20,
        'high_threshold': 30,
      },
    });
    expect(bodyOf(setFlagsOp), {
      'set_options': {...unset, 'set_flags': 3},
    });
    expect(bodyOf(clearFlagsOp), {
      'set_options': {...unset, 'clear_flags': 2},
    });
  });

  // documentation/sdk-usage.md, "Authorize Trustline (Issuer Only)"
  test('authorizes a trustline and revokes the authorization', () {
    final authorizeOp = SetTrustLineFlagsOperationBuilder(
      account,
      usd,
      0,
      1,
    ).build();
    final revokeOp = SetTrustLineFlagsOperationBuilder(
      account,
      usd,
      1,
      0,
    ).build();

    expect(bodyOf(authorizeOp), {
      'set_trust_line_flags': {
        'trustor': account,
        'asset': usdJson,
        'clear_flags': 0,
        'set_flags': 1,
      },
    });
    expect(bodyOf(revokeOp), {
      'set_trust_line_flags': {
        'trustor': account,
        'asset': usdJson,
        'clear_flags': 1,
        'set_flags': 0,
      },
    });
  });

  // documentation/sdk-usage.md, "Create Buy Offer", "Update Offer"
  test('builds a buy offer and the update of a sell offer', () {
    final buyOp = ManageBuyOfferOperationBuilder(
      Asset.NATIVE,
      usd,
      '50',
      '5',
    ).build();
    final updateOp = ManageSellOfferOperationBuilder(
      Asset.NATIVE,
      usd,
      '150',
      '0.22',
    ).setOfferId('12345').build();

    expect(bodyOf(buyOp), {
      'manage_buy_offer': {
        'selling': 'native',
        'buying': usdJson,
        'buy_amount': '500000000',
        'price': {'n': 5, 'd': 1},
        'offer_id': '0',
      },
    });
    expect(bodyOf(updateOp), {
      'manage_sell_offer': {
        'selling': 'native',
        'buying': usdJson,
        'amount': '1500000000',
        'price': {'n': 11, 'd': 50},
        'offer_id': '12345',
      },
    });
  });

  // documentation/sdk-usage.md, "Predicates"
  test('builds and combines predicates', () {
    final anytime = Claimant.predicateUnconditional();
    final before = Claimant.predicateBeforeAbsoluteTime(1735689600);
    final afterOneDay = Claimant.predicateNot(
      Claimant.predicateBeforeRelativeTime(86400),
    );
    final timeWindow = Claimant.predicateAnd(
      afterOneDay,
      Claimant.predicateBeforeRelativeTime(86400 * 30),
    );
    final eitherCondition = Claimant.predicateOr(anytime, before);

    expect(anytime.toXdrJsonValue(), 'unconditional');
    expect(before.toXdrJsonValue(), {'before_absolute_time': '1735689600'});
    expect(timeWindow.toXdrJsonValue(), {
      'and': [
        {
          'not': {'before_relative_time': '86400'},
        },
        {'before_relative_time': '2592000'},
      ],
    });
    expect(eitherCondition.toXdrJsonValue(), {
      'or': [
        'unconditional',
        {'before_absolute_time': '1735689600'},
      ],
    });
  });

  // documentation/sdk-usage.md, "Pool Share Trustline", "Pool Share Assets"
  test('trusts the shares of a pool with ordered assets', () {
    final poolShareAsset = AssetTypePoolShare(
      assetA: Asset.NATIVE,
      assetB: usd,
    );
    final trustPoolOp = ChangeTrustOperationBuilder(
      poolShareAsset,
      ChangeTrustOperationBuilder.MAX_LIMIT,
    ).build();

    expect(bodyOf(trustPoolOp), {
      'change_trust': {
        'line': {
          'pool_share': {
            'liquidity_pool_constant_product': {
              'asset_a': 'native',
              'asset_b': usdJson,
              'fee': 30,
            },
          },
        },
        'limit': '9223372036854775807',
      },
    });
    expect(
      () => AssetTypePoolShare(assetA: usd, assetB: Asset.NATIVE),
      throwsA(
        isA<Exception>().having(
          (e) => '$e',
          'text',
          contains('Assets are in wrong order'),
        ),
      ),
    );
  });

  // documentation/sdk-usage.md, "Deposit Liquidity", "Withdraw Liquidity"
  test('deposits to and withdraws from a pool', () {
    final depositOp = LiquidityPoolDepositOperationBuilder(
      liquidityPoolId: poolId,
      maxAmountA: '1000',
      maxAmountB: '500',
      minPrice: '1.9',
      maxPrice: '2.1',
    ).build();
    final withdrawOp = LiquidityPoolWithdrawOperationBuilder(
      liquidityPoolId: poolId,
      amount: '100',
      minAmountA: '180',
      minAmountB: '90',
    ).build();

    expect(bodyOf(depositOp), {
      'liquidity_pool_deposit': {
        'liquidity_pool_id': poolStrKey,
        'max_amount_a': '10000000000',
        'max_amount_b': '5000000000',
        'min_price': {'n': 19, 'd': 10},
        'max_price': {'n': 21, 'd': 10},
      },
    });
    expect(bodyOf(withdrawOp), {
      'liquidity_pool_withdraw': {
        'liquidity_pool_id': poolStrKey,
        'amount': '1000000000',
        'min_amount_a': '1800000000',
        'min_amount_b': '900000000',
      },
    });
  });

  // documentation/sdk-usage.md, "Revoke Sponsorship"
  test('revokes the sponsorship of ledger entries', () {
    final revokeAccountOp = RevokeSponsorshipOperationBuilder()
        .revokeAccountSponsorship(account)
        .build();
    final revokeTrustlineOp = RevokeSponsorshipOperationBuilder()
        .revokeTrustlineSponsorship(account, usd)
        .build();
    final revokeDataOp = RevokeSponsorshipOperationBuilder()
        .revokeDataSponsorship(account, 'data_key')
        .build();

    expect(bodyOf(revokeAccountOp), {
      'revoke_sponsorship': {
        'ledger_entry': {
          'account': {'account_id': account},
        },
      },
    });
    expect(bodyOf(revokeTrustlineOp), {
      'revoke_sponsorship': {
        'ledger_entry': {
          'trustline': {'account_id': account, 'asset': usdJson},
        },
      },
    });
    expect(bodyOf(revokeDataOp), {
      'revoke_sponsorship': {
        'ledger_entry': {
          'data': {'account_id': account, 'data_name': 'data_key'},
        },
      },
    });
  });

  // documentation/sdk-usage.md, "Native XLM", "Credit Assets",
  // "Auto-Detect Code Length", "Canonical Form"
  test('creates assets and converts them to and from canonical form', () {
    final myToken = Asset.createNonNativeAsset('MYTOKEN', issuer);

    expect(Asset.createNonNativeAsset('USD', issuer), usd);
    expect(myToken, isA<AssetTypeCreditAlphaNum12>());
    expect(myToken, AssetTypeCreditAlphaNum12('MYTOKEN', issuer));
    expect(Asset.canonicalForm(usd), 'USD:$issuer');
    expect(Asset.createFromCanonicalForm('USD:$issuer'), usd);
    expect(Asset.canonicalForm(Asset.NATIVE), 'native');
  });
}
