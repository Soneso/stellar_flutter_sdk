@Timeout(const Duration(seconds: 60))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  test('resolves an address and its account ID', () async {
    const address = 'bob*soneso.com';
    const accountId =
        'GBVPKXWMAB3FIUJB6T7LF66DABKKA2ZHRHDOQZ25GBAEFZVHTBPJNOJI';

    final byName = await Federation.resolveStellarAddress(address);
    final byId = await Federation.resolveStellarAccountId(
      accountId,
      'https://stellarid.io/federation/',
    );

    for (final response in [byName, byId]) {
      expect(response.stellarAddress, address);
      expect(response.accountId, accountId);
      expect(response.memoType, 'text');
      expect(response.memo, 'hello memo text');
    }
  });
}
