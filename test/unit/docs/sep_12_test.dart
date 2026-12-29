import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../recording_client.dart';

const kycServer = 'https://api.anchor.com/kyc';
const anchorToml = 'GET https://anchor.example.com/.well-known/stellar.toml';
const getCustomer = 'GET $kycServer/customer';
const putCustomer = 'PUT $kycServer/customer';
const jwtToken = 'sep10-token';
const customerId = '391fb415-c223-4608-b2f5-dd1e91e3a986';
const accountId = 'GBWMCCC3NHSKLAOJDBKKYW7SSH2PFTTNVFKWSGLWGDLEBKLOVP5JLBBP';

void main() {
  late RecordingClient client;
  late KYCService kycService;

  setUp(() {
    client = RecordingClient();
    client.answer(getCustomer, '{"status": "ACCEPTED"}');
    client.answer(putCustomer, '{"id": "$customerId"}');
    kycService = KYCService(kycServer, httpClient: client);
  });

  StandardKYCFields janeDoe() =>
      StandardKYCFields()
        ..naturalPersonKYCFields = (NaturalPersonKYCFields()
          ..firstName = 'Jane'
          ..lastName = 'Doe');

  // documentation/sep/sep-12.md, "Quick example"
  test('finds the KYC server by domain, checks and submits data', () async {
    client.answer(anchorToml, 'KYC_SERVER="$kycServer"');
    client.answer(getCustomer, '{"status": "NEEDS_INFO"}');

    final kycService = await KYCService.fromDomain(
      'anchor.example.com',
      httpClient: client,
    );
    final request = GetCustomerInfoRequest();
    request.jwt = jwtToken;
    final response = await kycService.getCustomerInfo(request);

    final kycFields = janeDoe();
    kycFields.naturalPersonKYCFields!.emailAddress = 'jane@example.com';
    final putRequest = PutCustomerInfoRequest();
    putRequest.jwt = jwtToken;
    putRequest.kycFields = kycFields;
    final putResponse = await kycService.putCustomerInfo(putRequest);

    expect(response.status, 'NEEDS_INFO');
    expect(putResponse.id, customerId);

    expect(client.endpoints, [anchorToml, getCustomer, putCustomer]);
    expect(client.requests.map((request) => request.headers['Authorization']), [
      null,
      'Bearer $jwtToken',
      'Bearer $jwtToken',
    ]);
    expect(client.requests[1].url.queryParameters, isEmpty);
    expect(client.requests.last.multipartFields, {
      'first_name': 'Jane',
      'last_name': 'Doe',
      'email_address': 'jane@example.com',
    });
  });

  // documentation/sep/sep-12.md, "From Domain (Recommended)"
  test('uses the transfer server and sends the custom headers', () async {
    client.answer(anchorToml, 'TRANSFER_SERVER="$kycServer"');

    final kycService = await KYCService.fromDomain(
      'anchor.example.com',
      httpClient: client,
      httpRequestHeaders: {'User-Agent': 'MyWallet/1.0'},
    );
    await kycService.getCustomerInfo(GetCustomerInfoRequest()..jwt = jwtToken);

    expect(client.endpoints, [anchorToml, getCustomer]);
    expect(
      client.requests.map((request) => request.headers['User-Agent']),
      everyElement('MyWallet/1.0'),
    );
    final [tomlRequest, customerRequest] = client.requests;
    expect(tomlRequest.headers['Authorization'], isNull);
    expect(customerRequest.headers['Authorization'], 'Bearer $jwtToken');
    expect(customerRequest.url.queryParameters, isEmpty);
  });

  // documentation/sep/sep-12.md, "Checking customer status"
  test('gets the status with the needed and the provided fields', () async {
    client.answer(getCustomer, '''
{
  "id": "$customerId",
  "status": "NEEDS_INFO",
  "message": "One more document is needed.",
  "fields": {
    "id_type": {
      "type": "string",
      "description": "Government issued ID",
      "choices": ["Passport", "Drivers License"]
    },
    "email_address": {
      "type": "string",
      "description": "Email address of the customer",
      "optional": true
    }
  },
  "provided_fields": {
    "last_name": {"type": "string", "status": "ACCEPTED"},
    "photo_id_front": {
      "type": "binary",
      "status": "REJECTED",
      "error": "The photo is blurred."
    }
  }
}''');

    final request = GetCustomerInfoRequest();
    request.jwt = jwtToken;
    request.id = customerId;
    request.type = 'sep6-deposit';
    request.lang = 'de';
    final response = await kycService.getCustomerInfo(request);

    expect(response.status, 'NEEDS_INFO');
    expect(response.id, customerId);
    expect(response.message, 'One more document is needed.');
    expect(response.fields!.keys, ['id_type', 'email_address']);
    final idType = response.fields!['id_type']!;
    expect(idType.type, 'string');
    expect(idType.description, 'Government issued ID');
    expect(idType.optional, isNull);
    expect(idType.choices, ['Passport', 'Drivers License']);
    final emailAddress = response.fields!['email_address']!;
    expect(emailAddress.optional, isTrue);
    expect(emailAddress.choices, isNull);
    expect(response.providedFields!.keys, ['last_name', 'photo_id_front']);
    final lastName = response.providedFields!['last_name']!;
    expect(lastName.status, 'ACCEPTED');
    expect(lastName.error, isNull);
    final photo = response.providedFields!['photo_id_front']!;
    expect(photo.status, 'REJECTED');
    expect(photo.error, 'The photo is blurred.');

    expectAuthorizedRequests(client, jwtToken, [getCustomer]);
    expect(client.requests.single.url.queryParameters, {
      'id': customerId,
      'type': 'sep6-deposit',
      'lang': 'de',
    });
  });

  // documentation/sep/sep-12.md, "Complete natural person fields"
  test('submits every field of a natural person', () async {
    final personFields = NaturalPersonKYCFields();
    personFields.firstName = 'Jane';
    personFields.lastName = 'Doe';
    personFields.additionalName = 'Marie';
    personFields.address = '123 Main St, Apt 4B';
    personFields.city = 'San Francisco';
    personFields.stateOrProvince = 'CA';
    personFields.postalCode = '94102';
    personFields.addressCountryCode = 'USA';
    personFields.mobileNumber = '+14155551234';
    personFields.mobileNumberFormat = 'E.164';
    personFields.emailAddress = 'jane@example.com';
    personFields.languageCode = 'en';
    personFields.birthDate = DateTime(1990, 5, 15);
    personFields.birthPlace = 'New York, NY, USA';
    personFields.birthCountryCode = 'USA';
    personFields.taxId = '123-45-6789';
    personFields.taxIdName = 'SSN';
    personFields.occupation = 2512;
    personFields.employerName = 'Acme Corp';
    personFields.employerAddress = '456 Business Ave, New York, NY 10001';
    personFields.idType = 'passport';
    personFields.idNumber = 'AB123456';
    personFields.idCountryCode = 'USA';
    personFields.idIssueDate = DateTime(2020, 1, 15);
    personFields.idExpirationDate = DateTime(2030, 1, 15);
    personFields.sex = 'female';
    personFields.ipAddress = '192.168.1.1';
    personFields.referralId = 'REF123';

    final request = PutCustomerInfoRequest();
    request.jwt = jwtToken;
    request.kycFields = StandardKYCFields()
      ..naturalPersonKYCFields = personFields;
    request.type = 'sep6-deposit';
    final response = await kycService.putCustomerInfo(request);

    expect(response.id, customerId);
    expectAuthorizedRequests(client, jwtToken, [putCustomer]);
    expect(client.requests.single.multipartFields, {
      'type': 'sep6-deposit',
      'first_name': 'Jane',
      'last_name': 'Doe',
      'additional_name': 'Marie',
      'address': '123 Main St, Apt 4B',
      'city': 'San Francisco',
      'state_or_province': 'CA',
      'postal_code': '94102',
      'address_country_code': 'USA',
      'mobile_number': '+14155551234',
      'mobile_number_format': 'E.164',
      'email_address': 'jane@example.com',
      'language_code': 'en',
      'birth_date': '1990-05-15',
      'birth_place': 'New York, NY, USA',
      'birth_country_code': 'USA',
      'tax_id': '123-45-6789',
      'tax_id_name': 'SSN',
      'occupation': '2512',
      'employer_name': 'Acme Corp',
      'employer_address': '456 Business Ave, New York, NY 10001',
      'id_type': 'passport',
      'id_number': 'AB123456',
      'id_country_code': 'USA',
      'id_issue_date': '2020-01-15',
      'id_expiration_date': '2030-01-15',
      'sex': 'female',
      'ip_address': '192.168.1.1',
      'referral_id': 'REF123',
    });
  });

  // documentation/sep/sep-12.md, "Financial account information"
  test('submits the financial account of a person', () async {
    final financialFields = FinancialAccountKYCFields();
    financialFields.bankName = 'First National Bank';
    financialFields.bankAccountType = 'checking';
    financialFields.bankAccountNumber = '1234567890';
    financialFields.bankNumber = '021000021';
    financialFields.bankBranchNumber = '001';
    financialFields.bankPhoneNumber = '+18005551234';
    financialFields.externalTransferMemo = 'WIRE-REF-12345';
    financialFields.clabeNumber = '032180000118359719';
    financialFields.cbuNumber = '0110000000001234567890';
    financialFields.cbuAlias = 'mi.cuenta.arg';
    financialFields.mobileMoneyNumber = '+254712345678';
    financialFields.mobileMoneyProvider = 'M-Pesa';
    financialFields.cryptoAddress =
        '0x742d35Cc6634C0532925a3b844Bc9e7595f0AB12';
    final kycFields = janeDoe();
    kycFields.naturalPersonKYCFields!.financialAccountKYCFields =
        financialFields;

    final request = PutCustomerInfoRequest();
    request.jwt = jwtToken;
    request.kycFields = kycFields;
    await kycService.putCustomerInfo(request);

    expectAuthorizedRequests(client, jwtToken, [putCustomer]);
    expect(client.requests.single.multipartFields, {
      'first_name': 'Jane',
      'last_name': 'Doe',
      'bank_name': 'First National Bank',
      'bank_account_type': 'checking',
      'bank_account_number': '1234567890',
      'bank_number': '021000021',
      'bank_branch_number': '001',
      'bank_phone_number': '+18005551234',
      'external_transfer_memo': 'WIRE-REF-12345',
      'clabe_number': '032180000118359719',
      'cbu_number': '0110000000001234567890',
      'cbu_alias': 'mi.cuenta.arg',
      'mobile_money_number': '+254712345678',
      'mobile_money_provider': 'M-Pesa',
      'crypto_address': '0x742d35Cc6634C0532925a3b844Bc9e7595f0AB12',
    });
  });

  // documentation/sep/sep-12.md, "Uploading ID documents"
  test('uploads the documents of an existing customer', () async {
    // 0xff and the line break show that the bytes arrive unchanged.
    final idFrontBytes = Uint8List.fromList([0xff, 0xd8, 0xff, 13, 10, 1]);
    final idBackBytes = Uint8List.fromList([0xff, 0xd8, 0xff, 2]);
    final proofOfAddressBytes = Uint8List.fromList([3]);
    final proofOfIncomeBytes = Uint8List.fromList([4]);
    final selfieBytes = Uint8List.fromList([5]);

    final personFields = NaturalPersonKYCFields();
    personFields.idType = 'passport';
    personFields.photoIdFront = idFrontBytes;
    personFields.photoIdBack = idBackBytes;
    personFields.photoProofResidence = proofOfAddressBytes;
    personFields.proofOfIncome = proofOfIncomeBytes;
    personFields.proofOfLiveness = selfieBytes;

    final request = PutCustomerInfoRequest();
    request.jwt = jwtToken;
    request.id = customerId;
    request.kycFields = StandardKYCFields()
      ..naturalPersonKYCFields = personFields;
    await kycService.putCustomerInfo(request);

    expectAuthorizedRequests(client, jwtToken, [putCustomer]);
    expect(client.requests.single.multipartFields, {
      'id': customerId,
      'id_type': 'passport',
      'photo_id_front': idFrontBytes,
      'photo_id_back': idBackBytes,
      'photo_proof_residence': proofOfAddressBytes,
      'proof_of_income': proofOfIncomeBytes,
      'proof_of_liveness': selfieBytes,
    });
  });

  // documentation/sep/sep-12.md, "Organization KYC"
  test('submits every field of an organization', () async {
    final orgFields = OrganizationKYCFields();
    orgFields.name = 'Acme Corporation';
    orgFields.VATNumber = 'DE123456789';
    orgFields.registrationNumber = 'HRB 12345';
    orgFields.registrationDate = '2010-06-15';
    orgFields.registeredAddress = '456 Business Ave, Suite 100';
    orgFields.city = 'New York';
    orgFields.stateOrProvince = 'NY';
    orgFields.postalCode = '10001';
    orgFields.addressCountryCode = 'USA';
    orgFields.numberOfShareholders = 3;
    orgFields.shareholderName = 'John Smith';
    orgFields.directorName = 'Jane Doe';
    orgFields.website = 'https://acme-corp.example.com';
    orgFields.email = 'contact@acme-corp.example.com';
    orgFields.phone = '+12125551234';
    final orgFinancialFields = FinancialAccountKYCFields();
    orgFinancialFields.bankName = 'Business Bank';
    orgFinancialFields.bankAccountNumber = '9876543210';
    orgFinancialFields.bankNumber = '021000021';
    orgFields.financialAccountKYCFields = orgFinancialFields;

    final request = PutCustomerInfoRequest();
    request.jwt = jwtToken;
    request.kycFields = StandardKYCFields()..organizationKYCFields = orgFields;
    await kycService.putCustomerInfo(request);

    expectAuthorizedRequests(client, jwtToken, [putCustomer]);
    expect(client.requests.single.multipartFields, {
      'organization.name': 'Acme Corporation',
      'organization.VAT_number': 'DE123456789',
      'organization.registration_number': 'HRB 12345',
      'organization.registration_date': '2010-06-15',
      'organization.registered_address': '456 Business Ave, Suite 100',
      'organization.city': 'New York',
      'organization.state_or_province': 'NY',
      'organization.postal_code': '10001',
      'organization.address_country_code': 'USA',
      'organization.number_of_shareholders': '3',
      'organization.shareholder_name': 'John Smith',
      'organization.director_name': 'Jane Doe',
      'organization.website': 'https://acme-corp.example.com',
      'organization.email': 'contact@acme-corp.example.com',
      'organization.phone': '+12125551234',
      'organization.bank_name': 'Business Bank',
      'organization.bank_account_number': '9876543210',
      'organization.bank_number': '021000021',
    });
  });

  // documentation/sep/sep-12.md, "Using custom fields"
  test('submits custom fields and files', () async {
    final document = Uint8List.fromList([0x25, 0x50, 0x44, 0x46]);

    final request = PutCustomerInfoRequest();
    request.jwt = jwtToken;
    request.id = customerId;
    request.customFields = {
      'custom_field_1': 'custom value',
      'anchor_specific_id': 'ABC123',
    };
    request.customFiles = {'additional_document': document};
    await kycService.putCustomerInfo(request);

    expectAuthorizedRequests(client, jwtToken, [putCustomer]);
    expect(client.requests.single.multipartFields, {
      'id': customerId,
      'custom_field_1': 'custom value',
      'anchor_specific_id': 'ABC123',
      'additional_document': document,
    });
  });

  // documentation/sep/sep-12.md, "Verifying contact information"
  test('submits the code of a field that needs verification', () async {
    client.answer(getCustomer, '''
{
  "id": "$customerId",
  "status": "NEEDS_INFO",
  "provided_fields": {
    "mobile_number": {"type": "string", "status": "VERIFICATION_REQUIRED"}
  }
}''');

    final getRequest = GetCustomerInfoRequest();
    getRequest.jwt = jwtToken;
    getRequest.id = customerId;
    final response = await kycService.getCustomerInfo(getRequest);

    final putRequest = PutCustomerInfoRequest();
    putRequest.jwt = jwtToken;
    putRequest.id = customerId;
    putRequest.customFields = {'mobile_number_verification': '123456'};
    final verifyResponse = await kycService.putCustomerInfo(putRequest);

    expect(
      response.providedFields!['mobile_number']!.status,
      'VERIFICATION_REQUIRED',
    );
    expect(verifyResponse.id, customerId);

    expectAuthorizedRequests(client, jwtToken, [getCustomer, putCustomer]);
    expect(client.requests.first.url.queryParameters, {'id': customerId});
    expect(client.requests.last.multipartFields, {
      'id': customerId,
      'mobile_number_verification': '123456',
    });
  });

  // documentation/sep/sep-12.md, "Deprecated verification endpoint"
  test('submits codes to the deprecated endpoint', () async {
    const putVerification = 'PUT $kycServer/customer/verification';
    client.answer(
      putVerification,
      '{"id": "$customerId", "status": "ACCEPTED"}',
    );

    final request = PutCustomerVerificationRequest();
    request.jwt = jwtToken;
    request.id = customerId;
    request.verificationFields = {
      'mobile_number_verification': '123456',
      'email_address_verification': 'ABC123',
    };
    final response = await kycService.putCustomerVerification(request);

    expect(response.status, 'ACCEPTED');
    expectAuthorizedRequests(client, jwtToken, [putVerification]);
    expect(client.requests.single.multipartFields, {
      'id': customerId,
      'mobile_number_verification': '123456',
      'email_address_verification': 'ABC123',
    });
  });

  // documentation/sep/sep-12.md, "Upload a file"
  test('uploads a file and refers to it by its ID', () async {
    const postFile = 'POST $kycServer/customer/files';
    client.answer(postFile, '''
{
  "file_id": "file_abc123",
  "content_type": "image/jpeg",
  "size": 4,
  "expires_at": "2024-02-01T10:40:14Z"
}''');

    final fileBytes = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0]);
    final fileResponse = await kycService.postCustomerFile(fileBytes, jwtToken);
    final request = PutCustomerInfoRequest();
    request.jwt = jwtToken;
    request.id = customerId;
    request.customFields = {'photo_id_front_file_id': fileResponse.fileId};
    await kycService.putCustomerInfo(request);

    expect(fileResponse.fileId, 'file_abc123');
    expect(fileResponse.contentType, 'image/jpeg');
    expect(fileResponse.size, 4);
    expect(fileResponse.expiresAt, '2024-02-01T10:40:14Z');

    expectAuthorizedRequests(client, jwtToken, [postFile, putCustomer]);
    expect(client.requests.first.multipartFields, {'file': fileBytes});
    expect(client.requests.last.multipartFields, {
      'id': customerId,
      'photo_id_front_file_id': 'file_abc123',
    });
  });

  // documentation/sep/sep-12.md, "Retrieve file information"
  test('gets files by file ID and by customer ID', () async {
    const getFiles = 'GET $kycServer/customer/files';
    client.answer(getFiles, '''
{
  "files": [
    {
      "file_id": "file_abc123",
      "content_type": "image/png",
      "size": 6134063,
      "customer_id": "$customerId"
    },
    {"file_id": "file_def456", "content_type": "image/jpeg", "size": 4089371}
  ]
}''');

    final response = await kycService.getCustomerFiles(
      jwtToken,
      fileId: 'file_abc123',
    );
    await kycService.getCustomerFiles(jwtToken, customerId: customerId);

    final [first, second] = response.files;
    expect(first.fileId, 'file_abc123');
    expect(first.contentType, 'image/png');
    expect(first.size, 6134063);
    expect(first.customerId, customerId);
    expect(second.fileId, 'file_def456');
    expect(second.contentType, 'image/jpeg');
    expect(second.customerId, isNull);

    expectAuthorizedRequests(client, jwtToken, [getFiles, getFiles]);
    expect(client.requests.map((request) => request.url.queryParameters), [
      {'file_id': 'file_abc123'},
      {'customer_id': customerId},
    ]);
  });

  // documentation/sep/sep-12.md, "Callback notifications"
  test('registers a callback URL', () async {
    const putCallback = 'PUT $kycServer/customer/callback';
    client.answer(putCallback, '');

    final request = PutCustomerCallbackRequest();
    request.jwt = jwtToken;
    request.id = customerId;
    request.url = 'https://myapp.com/kyc-callback';
    final response = await kycService.putCustomerCallback(request);

    expect(response.statusCode, 200);
    expectAuthorizedRequests(client, jwtToken, [putCallback]);
    expect(client.requests.single.multipartFields, {
      'url': 'https://myapp.com/kyc-callback',
      'id': customerId,
    });
  });

  // documentation/sep/sep-12.md, "Deleting customer data"
  test('deletes the data of an account and of a memo', () async {
    const deleteCustomer = 'DELETE $kycServer/customer/$accountId';
    client.answer(deleteCustomer, '');

    final response = await kycService.deleteCustomer(
      accountId,
      null,
      null,
      jwtToken,
    );
    await kycService.deleteCustomer(accountId, '12345', 'id', jwtToken);

    expect(response.statusCode, 200);
    expectAuthorizedRequests(client, jwtToken, [
      deleteCustomer,
      deleteCustomer,
    ]);
    expect(client.requests.map((request) => request.multipartFields), [
      <String, Object>{},
      {'memo': '12345', 'memo_type': 'id'},
    ]);
  });

  // documentation/sep/sep-12.md, "Shared/omnibus accounts"
  test('identifies a customer of a shared account by memo', () async {
    final getRequest = GetCustomerInfoRequest();
    getRequest.jwt = jwtToken;
    getRequest.account = accountId;
    getRequest.memo = '12345';
    getRequest.memoType = 'id';
    await kycService.getCustomerInfo(getRequest);

    final putRequest = PutCustomerInfoRequest();
    putRequest.jwt = jwtToken;
    putRequest.kycFields = janeDoe();
    putRequest.memo = '12345';
    putRequest.memoType = 'id';
    await kycService.putCustomerInfo(putRequest);

    expectAuthorizedRequests(client, jwtToken, [getCustomer, putCustomer]);
    expect(client.requests.first.url.queryParameters, {
      'account': accountId,
      'memo': '12345',
      'memo_type': 'id',
    });
    expect(client.requests.last.multipartFields, {
      'first_name': 'Jane',
      'last_name': 'Doe',
      'memo': '12345',
      'memo_type': 'id',
    });
  });

  // documentation/sep/sep-12.md, "Contract accounts (C... addresses)"
  test('identifies a contract account', () async {
    const contractAccount =
        'CA3D5KRYM6CB7OWQ6TWYRR3Z4T7GNZLKERYNZGGA5SOAOPIFY6YQGAXE';

    final getRequest = GetCustomerInfoRequest();
    getRequest.jwt = jwtToken;
    getRequest.account = contractAccount;
    await kycService.getCustomerInfo(getRequest);

    final putRequest = PutCustomerInfoRequest();
    putRequest.jwt = jwtToken;
    putRequest.account = contractAccount;
    putRequest.kycFields = janeDoe();
    await kycService.putCustomerInfo(putRequest);

    expectAuthorizedRequests(client, jwtToken, [getCustomer, putCustomer]);
    expect(client.requests.first.url.queryParameters, {
      'account': contractAccount,
    });
    expect(client.requests.last.multipartFields, {
      'account': contractAccount,
      'first_name': 'Jane',
      'last_name': 'Doe',
    });
  });

  // documentation/sep/sep-12.md, "Transaction-based KYC"
  test('links the data to a transaction', () async {
    client.answer(getCustomer, '''
{
  "status": "NEEDS_INFO",
  "fields": {"proof_of_income": {"type": "binary"}}
}''');

    final getRequest = GetCustomerInfoRequest();
    getRequest.jwt = jwtToken;
    getRequest.transactionId = 'tx_abc123';
    getRequest.type = 'sep6';
    final response = await kycService.getCustomerInfo(getRequest);

    final putRequest = PutCustomerInfoRequest();
    putRequest.jwt = jwtToken;
    putRequest.kycFields = janeDoe();
    putRequest.transactionId = 'tx_abc123';
    putRequest.type = 'sep6';
    await kycService.putCustomerInfo(putRequest);

    expect(response.fields!.keys, ['proof_of_income']);
    expectAuthorizedRequests(client, jwtToken, [getCustomer, putCustomer]);
    expect(client.requests.first.url.queryParameters, {
      'transaction_id': 'tx_abc123',
      'type': 'sep6',
    });
    expect(client.requests.last.multipartFields, {
      'transaction_id': 'tx_abc123',
      'type': 'sep6',
      'first_name': 'Jane',
      'last_name': 'Doe',
    });
  });

  // documentation/sep/sep-12.md, "Error handling"
  test('throws or returns an error answer', () async {
    const body = '{"error": "customer not found"}';
    const putCallback = 'PUT $kycServer/customer/callback';
    const deleteCustomer = 'DELETE $kycServer/customer/$accountId';
    for (final endpoint in [
      getCustomer,
      putCustomer,
      putCallback,
      deleteCustomer,
    ]) {
      client.answer(endpoint, body, status: 404);
    }
    final errorResponse = throwsA(
      isA<ErrorResponse>()
          .having((e) => e.code, 'code', 404)
          .having((e) => e.body, 'body', body),
    );

    await expectLater(
      kycService.getCustomerInfo(
        GetCustomerInfoRequest()
          ..jwt = jwtToken
          ..id = customerId,
      ),
      errorResponse,
    );
    await expectLater(
      kycService.putCustomerInfo(
        PutCustomerInfoRequest()
          ..jwt = jwtToken
          ..id = customerId,
      ),
      errorResponse,
    );
    final callbackResponse = await kycService.putCustomerCallback(
      PutCustomerCallbackRequest()
        ..jwt = jwtToken
        ..url = 'https://myapp.com/kyc-callback',
    );
    final deleteResponse = await kycService.deleteCustomer(
      accountId,
      null,
      null,
      jwtToken,
    );

    expect(callbackResponse.statusCode, 404);
    expect(deleteResponse.statusCode, 404);
    expectAuthorizedRequests(client, jwtToken, [
      getCustomer,
      putCustomer,
      putCallback,
      deleteCustomer,
    ]);
    final [getRequest, ...multipartRequests] = client.requests;
    expect(getRequest.url.queryParameters, {'id': customerId});
    expect(multipartRequests.map((request) => request.multipartFields), [
      {'id': customerId},
      {'url': 'https://myapp.com/kyc-callback'},
      <String, Object>{},
    ]);
  });
}
