@Timeout(Duration(minutes: 1))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  final sdk = StellarSDK.TESTNET;

  test('testnet is healthy', () async {
    final health = await StellarSDK(
      'https://horizon-testnet.stellar.org',
    ).health.execute();

    expect(health.databaseConnected, isTrue);
    expect(health.coreUp, isTrue);
    expect(health.coreSynced, isTrue);
    expect(health.isHealthy, isTrue);
  });

  test('the root names the network, its protocol and its ledgers', () async {
    final root = await sdk.root();
    final ledgers = await sdk.ledgers
        .order(RequestBuilderOrder.DESC)
        .limit(1)
        .execute();

    expect(root.networkPassphrase, 'Test SDF Network ; September 2015');
    expect(root.currentProtocolVersion, ledgers.records.single.protocolVersion);
    expect(
      root.supportedProtocolVersion,
      greaterThanOrEqualTo(root.currentProtocolVersion),
    );
    expect(
      root.coreSupportedProtocolVersion,
      greaterThanOrEqualTo(root.currentProtocolVersion),
    );
    expect(root.historyElderLedger, greaterThan(0));
    expect(root.historyLatestLedger, greaterThan(root.historyElderLedger));
    expect(
      root.ingestLatestLedger,
      greaterThanOrEqualTo(root.historyLatestLedger),
    );
    // Horizon asks core on its own schedule, so the latest ledger of core can
    // be on either side of the latest one of the history.
    expect(root.coreLatestLedger, greaterThan(root.historyElderLedger));
  });

  test('fee stats are ordered from the minimum to the maximum', () async {
    final stats = await sdk.feeStats.execute();

    expect(int.parse(stats.lastLedger), greaterThan(0));
    expect(
      int.parse(stats.lastLedgerBaseFee),
      greaterThanOrEqualTo(AbstractTransaction.MIN_BASE_FEE),
    );
    expect(
      double.parse(stats.lastLedgerCapacityUsage),
      greaterThanOrEqualTo(0),
    );

    final charged = stats.feeCharged;
    final maxFee = stats.maxFee;
    for (final (mode, distribution) in [
      (
        charged.mode,
        [
          charged.min,
          charged.p10,
          charged.p20,
          charged.p30,
          charged.p40,
          charged.p50,
          charged.p60,
          charged.p70,
          charged.p80,
          charged.p90,
          charged.p95,
          charged.p99,
          charged.max,
        ],
      ),
      (
        maxFee.mode,
        [
          maxFee.min,
          maxFee.p10,
          maxFee.p20,
          maxFee.p30,
          maxFee.p40,
          maxFee.p50,
          maxFee.p60,
          maxFee.p70,
          maxFee.p80,
          maxFee.p90,
          maxFee.p95,
          maxFee.p99,
          maxFee.max,
        ],
      ),
    ]) {
      final fees = distribution.map(int.parse).toList();
      expect(
        fees.first,
        greaterThanOrEqualTo(AbstractTransaction.MIN_BASE_FEE),
      );
      expect(fees, [...fees]..sort());
      expect(int.parse(mode), inInclusiveRange(fees.first, fees.last));
    }
  });

  test('ledgers form a chain over two pages', () async {
    const limit = 10;
    final firstPage = await sdk.ledgers
        .order(RequestBuilderOrder.DESC)
        .limit(limit)
        .execute();
    final secondPage = (await firstPage.getNextPage(sdk.httpClient))!;
    expect(firstPage.records, hasLength(limit));
    expect(secondPage.records, hasLength(limit));
    final ledgers = firstPage.records + secondPage.records;
    for (var i = 1; i < ledgers.length; i++) {
      expect(ledgers[i].sequence, ledgers[i - 1].sequence - 1);
      expect(ledgers[i].hash, ledgers[i - 1].prevHash);
    }

    final listed = ledgers.last;
    final ledger = await sdk.ledgers.ledger(listed.sequence);
    expect(ledger.sequence, listed.sequence);
    expect(ledger.hash, listed.hash);
    expect(ledger.headerXdr, listed.headerXdr);

    final header = XdrLedgerHeader.fromBase64EncodedXdrString(ledger.headerXdr);
    expect(header.ledgerSeq.uint32, ledger.sequence);
    expect(
      header.totalCoins.int64,
      Util.decimalStringToStroops(ledger.totalCoins),
    );
    expect(header.feePool.int64, Util.decimalStringToStroops(ledger.feePool));
    expect(header.baseFee.uint32, ledger.baseFeeInStroops);
    expect(header.baseReserve.uint32, ledger.baseReserveInStroops);
    expect(header.ledgerVersion.uint32, ledger.protocolVersion);
  });
}
