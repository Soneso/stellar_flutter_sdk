@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'anchor_test_support.dart';

void main() {
  test('requests a deposit and sends the data of the customer', () async {
    final (:accountId, :token) = await logInAtAnchor();
    // The anchor pays the deposit in the background once it has the data of the
    // customer. A deposit it cannot pay holds up its queue for everybody.
    await fundTestAccountAndAwaitVisibility(
      accountId,
      horizon: StellarSDK.TESTNET,
    );
    final transferService = await TransferServerService.fromDomain(
      anchorDomain,
    );

    final info = await transferService.info();
    // The account can receive the native asset without a trustline.
    const assetCode = 'native';
    final asset = info.depositAssets![assetCode]!;
    expect(asset.enabled, isTrue);
    const amount = 1;
    expect(asset.minAmount!, lessThanOrEqualTo(amount));
    expect(asset.maxAmount!, greaterThanOrEqualTo(amount));

    final fundingMethod = asset.fields!['type']!.choices!.first;
    final deposit = await transferService.deposit(
      DepositRequest(
        assetCode: assetCode,
        account: accountId,
        amount: '$amount',
        // SEP-6 requires funding_method and keeps type as its deprecated name.
        type: fundingMethod,
        extraFields: {'funding_method': fundingMethod},
        jwt: token,
      ),
    );
    final transactionId = deposit.id!;

    final response = await transferService.transaction(
      AnchorTransactionRequest(id: transactionId, jwt: token),
    );
    expect(response.transaction.id, transactionId);
    expect(response.transaction.kind, 'deposit');

    await _sendCustomerData(transactionId, token);
  });
}

/// Answers every request of the anchor for data of the customer until it
/// accepts the customer, for at most 60 seconds.
///
/// The anchor asks for more fields once it has processed the deposit in the
/// background.
Future<void> _sendCustomerData(String transactionId, String token) async {
  const limit = Duration(seconds: 60);
  const pause = Duration(seconds: 1);
  const customerType = 'sep6';
  final service = await KYCService.fromDomain(anchorDomain);
  final request = GetCustomerInfoRequest()
    ..jwt = token
    ..type = customerType
    ..transactionId = transactionId;

  var customer = await service.getCustomerInfo(request);
  expect(customer.status, 'NEEDS_INFO');
  String? customerId;
  final customFields = <String>{};
  final watch = Stopwatch()..start();
  while (customer.status != 'ACCEPTED') {
    if (watch.elapsed > limit) {
      fail(
        'The anchor did not accept the customer within ${limit.inSeconds} '
        'seconds, last status: ${customer.status}',
      );
    }
    final requiredFields = {
      for (final MapEntry(key: name, value: field)
          in (customer.fields ?? const {}).entries)
        if (field.optional != true && field.type != 'binary') name: field,
    };
    if (requiredFields.isNotEmpty) {
      final data = _customerData(requiredFields)
        ..jwt = token
        ..type = customerType
        ..transactionId = transactionId;
      customerId = (await service.putCustomerInfo(data)).id;
      customFields.addAll(data.customFields!.keys);
    }
    await Future.delayed(pause);
    customer = await service.getCustomerInfo(request);
  }

  expect(customer.id, customerId);
  final providedFields = customer.providedFields!.keys;
  expect(providedFields, contains(_firstNameField));
  // The anchor accepts postal_code and does not list it as provided, so one of
  // the custom fields is enough.
  expect(customFields.intersection(providedFields.toSet()), isNotEmpty);
}

const _firstNameField = NaturalPersonKYCFields.first_name_field_key;
const _inventedWord = 'Testvalue';

/// A value for each of [requiredFields]: the first name in the typed field of
/// the SDK, the others under the names the anchor uses.
PutCustomerInfoRequest _customerData(
  Map<String, GetCustomerInfoField> requiredFields,
) {
  final data = PutCustomerInfoRequest()
    ..customFields = {
      for (final MapEntry(key: name, value: field) in requiredFields.entries)
        if (name != _firstNameField) name: _valueFor(name, field.choices),
    };
  if (requiredFields.containsKey(_firstNameField)) {
    data.kycFields = StandardKYCFields()
      ..naturalPersonKYCFields = (NaturalPersonKYCFields()
        ..firstName = _inventedWord);
  }
  return data;
}

/// A valid value for the SEP-9 field [name]: the first of [choices] where the
/// anchor lists any.
String _valueFor(String name, List<String>? choices) =>
    choices?.firstOrNull ??
    switch (name) {
      'birth_date' || 'id_issue_date' => '2001-02-03',
      'id_expiration_date' => '2091-02-03',
      'email_address' => 'customer@example.com',
      'address_country_code' ||
      'birth_country_code' ||
      'id_country_code' => 'USA',
      _ => _inventedWord,
    };
