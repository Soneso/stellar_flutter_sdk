@Timeout(Duration(minutes: 5))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

/// A funded account that sponsored the creation and the trustline of a second
/// one, with the state it had before.
typedef _Sponsorship = ({
  String sponsorId,
  String sponsoredId,
  Asset iom,
  BigInt sponsorStroopsBefore,
  BigInt sponsorSequenceBefore,
  TransactionResponse transaction,
});

/// In one transaction the sponsor trusts IOM, begins to sponsor a new account,
/// creates it with 10 XLM and lets it trust IOM. After the end of the
/// sponsorship it becomes a signer of the new account with weight 2.
Future<_Sponsorship> _createSponsorship() async {
  final (sponsor, issuer) = await twoFundedKeyPairs(_sdk);
  final sponsored = KeyPair.random();
  final sponsorId = sponsor.accountId;
  final sponsoredId = sponsored.accountId;
  final iom = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);

  final account = await _sdk.accounts.account(sponsorId);
  final stroopsBefore = nativeStroops(account);
  final sequenceBefore = account.sequenceNumber;
  final transaction = await submit(
    _sdk,
    [
      ChangeTrustOperationBuilder(iom, '1000').build(),
      BeginSponsoringFutureReservesOperationBuilder(sponsoredId).build(),
      CreateAccountOperationBuilder(sponsoredId, '10').build(),
      ChangeTrustOperationBuilder(
        iom,
        ChangeTrustOperationBuilder.MAX_LIMIT,
      ).setSourceAccount(sponsoredId).build(),
      EndSponsoringFutureReservesOperationBuilder()
          .setSourceAccount(sponsoredId)
          .build(),
      SetOptionsOperationBuilder()
          .setSourceAccount(sponsoredId)
          .setSigner(sponsor.xdrSignerKey, 2)
          .build(),
    ],
    source: account,
    signers: [sponsor, sponsored],
  );
  return (
    sponsorId: sponsorId,
    sponsoredId: sponsoredId,
    iom: iom,
    sponsorStroopsBefore: stroopsBefore,
    sponsorSequenceBefore: sequenceBefore,
    transaction: transaction,
  );
}

void main() {
  test('account details show reserves and their sponsor', () async {
    final sponsorship = await _createSponsorship();
    final transaction = sponsorship.transaction;
    final sponsorId = sponsorship.sponsorId;
    final sponsoredId = sponsorship.sponsoredId;
    final sponsor = await readIngested(
      () => _sdk.accounts.account(sponsorId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: transaction.ledger,
    );
    final sponsored = await readIngested(
      () => _sdk.accounts.account(sponsoredId),
    );

    expect(
      nativeStroops(sponsor),
      sponsorship.sponsorStroopsBefore -
          Util.decimalStringToStroops('10') -
          BigInt.from(transaction.feeCharged),
    );
    expect(sponsor.subentryCount, 1);
    expect(sponsor.numSponsoring, 3);
    expect(sponsor.numSponsored, 0);
    expect(sponsor.sponsor, isNull);
    expect(sponsor.signers.map((signer) => (signer.key, signer.weight)), [
      (sponsorId, 1),
    ]);
    expect(
      sponsor.sequenceNumber,
      sponsorship.sponsorSequenceBefore + BigInt.one,
    );
    expect(sponsor.sequenceLedger, transaction.ledger);
    final closeTime = DateTime.parse(transaction.createdAt);
    expect(
      sponsor.sequenceTime,
      '${closeTime.millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond}',
    );

    expect(balanceOf(sponsored, Asset.NATIVE)!.balance, '10.0000000');
    expect(sponsored.subentryCount, 2);
    expect(sponsored.numSponsoring, 0);
    expect(sponsored.numSponsored, 3);
    expect(sponsored.sponsor, sponsorId);
    expect(
      sponsored.signers.map((signer) => (signer.key, signer.weight)),
      unorderedEquals([(sponsoredId, 1), (sponsorId, 2)]),
    );
    // An account starts with the ledger of its creation in the upper 32 bits.
    expect(sponsored.sequenceNumber, BigInt.from(transaction.ledger) << 32);

    for (final (account, limit, trustlineSponsor) in [
      (sponsor, '1000.0000000', null),
      (sponsored, '922337203685.4775807', sponsorId),
    ]) {
      final trustline = balanceOf(account, sponsorship.iom)!;
      expect(trustline.balance, '0.0000000');
      expect(trustline.limit, limit);
      expect(trustline.sponsor, trustlineSponsor);
      expect(
        account.signers.map((signer) => signer.sponsor),
        everyElement(isNull),
      );
      expect(account.thresholds.lowThreshold, 0);
      expect(account.thresholds.medThreshold, 0);
      expect(account.thresholds.highThreshold, 0);
      expect(account.flags.authRequired, isFalse);
      expect(account.flags.authRevocable, isFalse);
      expect(account.flags.authImmutable, isFalse);
      expect(account.flags.clawbackEnabled, isFalse);
    }
  });

  test('accounts are found by asset, signer and sponsor', () async {
    final sponsorship = await _createSponsorship();
    final sponsorId = sponsorship.sponsorId;
    final sponsoredId = sponsorship.sponsoredId;
    await readIngested(() => _sdk.accounts.account(sponsoredId));

    Iterable<String> ids(Page<AccountResponse> page) =>
        page.records.map((account) => account.accountId);
    final both = unorderedEquals([sponsorId, sponsoredId]);
    expect(ids(await _sdk.accounts.forAsset(sponsorship.iom).execute()), both);
    expect(ids(await _sdk.accounts.forSigner(sponsorId).execute()), both);
    expect(ids(await _sdk.accounts.forSponsor(sponsorId).execute()), [
      sponsoredId,
    ]);

    final firstPage = await _sdk.accounts
        .forSigner(sponsorId)
        .limit(1)
        .execute();
    final secondPage = (await firstPage.getNextPage(_sdk.httpClient))!;
    expect(firstPage.records, hasLength(1));
    expect([...ids(firstPage), ...ids(secondPage)], both);
    final thirdPage = (await secondPage.getNextPage(_sdk.httpClient))!;
    expect(thirdPage.records, isEmpty);
  });

  test('a data entry is read by its name until it is deleted', () async {
    final keyPair = KeyPair.random();
    final accountId = keyPair.accountId;
    await fundTestAccountAndAwaitVisibility(accountId, horizon: _sdk);
    final account = await _sdk.accounts.account(accountId);
    const name = 'soneso';
    final value = utf8.encode('is süper');

    await submit(
      _sdk,
      [ManageDataOperationBuilder(name, value).build()],
      source: account,
      signers: [keyPair],
    );
    final entry = await readIngested(
      () => _sdk.accounts.accountData(accountId, name),
    );
    expect(entry.decodedValue, value);
    expect(entry.decodedString, 'is süper');

    final deletion = await submit(
      _sdk,
      [ManageDataOperationBuilder(name, null).build()],
      source: account,
      signers: [keyPair],
    );
    await readIngested(
      () => _sdk.accounts.account(accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: deletion.ledger,
    );
    await expectLater(
      _sdk.accounts.accountData(accountId, name),
      throwsNotFound,
    );
  });
}
