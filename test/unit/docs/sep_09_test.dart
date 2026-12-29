import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../recording_client.dart';

const jwtToken = 'sep10-token';

void main() {
  // documentation/sep/sep-09.md, "Quick Example" and "Natural Person Fields"
  test('names the fields of a person', () {
    final person = NaturalPersonKYCFields();
    person.firstName = 'Maria';
    person.lastName = 'Garcia';
    person.additionalName = 'Elena';
    person.birthDate = DateTime(1985, 3, 20);
    person.birthPlace = 'Madrid, Spain';
    person.birthCountryCode = 'ESP';
    person.sex = 'female';
    person.emailAddress = 'maria@example.com';
    person.mobileNumber = '+34612345678';
    person.mobileNumberFormat = 'E.164';
    person.addressCountryCode = 'ESP';
    person.stateOrProvince = 'Madrid';
    person.city = 'Madrid';
    person.postalCode = '28001';
    person.address = 'Calle Mayor 10\n28001 Madrid\nSpain';
    person.occupation = 2511;
    person.employerName = 'Tech Corp';
    person.employerAddress = 'Paseo de la Castellana 50, Madrid';
    person.taxId = '12345678Z';
    person.taxIdName = 'NIF';
    person.idType = 'passport';
    person.idNumber = 'AB1234567';
    person.idCountryCode = 'ESP';
    person.idIssueDate = DateTime(2020, 1, 15);
    person.idExpirationDate = DateTime(2030, 1, 14);
    person.languageCode = 'es';
    person.ipAddress = '192.168.1.1';
    person.referralId = 'partner-12345';

    expect(person.fields(), {
      'first_name': 'Maria',
      'last_name': 'Garcia',
      'additional_name': 'Elena',
      'birth_date': '1985-03-20',
      'birth_place': 'Madrid, Spain',
      'birth_country_code': 'ESP',
      'sex': 'female',
      'email_address': 'maria@example.com',
      'mobile_number': '+34612345678',
      'mobile_number_format': 'E.164',
      'address_country_code': 'ESP',
      'state_or_province': 'Madrid',
      'city': 'Madrid',
      'postal_code': '28001',
      'address': 'Calle Mayor 10\n28001 Madrid\nSpain',
      'occupation': '2511',
      'employer_name': 'Tech Corp',
      'employer_address': 'Paseo de la Castellana 50, Madrid',
      'tax_id': '12345678Z',
      'tax_id_name': 'NIF',
      'id_type': 'passport',
      'id_number': 'AB1234567',
      'id_country_code': 'ESP',
      'id_issue_date': '2020-01-15',
      'id_expiration_date': '2030-01-14',
      'language_code': 'es',
      'ip_address': '192.168.1.1',
      'referral_id': 'partner-12345',
    });
  });

  // documentation/sep/sep-09.md, "Document Uploads"
  test('keeps the documents of a person apart from the text', () {
    final person = NaturalPersonKYCFields();
    person.firstName = 'John';
    person.lastName = 'Doe';
    person.photoIdFront = Uint8List.fromList([1]);
    person.photoIdBack = Uint8List.fromList([2]);
    person.notaryApprovalOfPhotoId = Uint8List.fromList([3]);
    person.photoProofResidence = Uint8List.fromList([4]);
    person.proofOfIncome = Uint8List.fromList([5]);
    person.proofOfLiveness = Uint8List.fromList([6]);

    expect(person.fields(), {'first_name': 'John', 'last_name': 'Doe'});
    expect(person.files(), {
      'photo_id_front': [1],
      'photo_id_back': [2],
      'notary_approval_of_photo_id': [3],
      'photo_proof_residence': [4],
      'proof_of_income': [5],
      'proof_of_liveness': [6],
    });
  });

  // documentation/sep/sep-09.md, "Organization Fields"
  test('names the fields and documents of an organization', () {
    final org = OrganizationKYCFields();
    org.name = 'Acme Corporation S.L.';
    org.VATNumber = 'ESB12345678';
    org.registrationNumber = 'B-12345678';
    org.registrationDate = '2015-06-01';
    org.registeredAddress = 'Calle Gran Via 100, 28013 Madrid, Spain';
    org.numberOfShareholders = 3;
    org.shareholderName = 'John Smith';
    org.directorName = 'Jane Doe';
    org.addressCountryCode = 'ESP';
    org.stateOrProvince = 'Madrid';
    org.city = 'Madrid';
    org.postalCode = '28013';
    org.website = 'https://acme-corp.example.com';
    org.email = 'compliance@acme-corp.example.com';
    org.phone = '+34911234567';
    org.photoIncorporationDoc = Uint8List.fromList([1]);
    org.photoProofAddress = Uint8List.fromList([2]);

    expect(org.fields(), {
      'organization.name': 'Acme Corporation S.L.',
      'organization.VAT_number': 'ESB12345678',
      'organization.registration_number': 'B-12345678',
      'organization.registration_date': '2015-06-01',
      'organization.registered_address':
          'Calle Gran Via 100, 28013 Madrid, Spain',
      'organization.number_of_shareholders': '3',
      'organization.shareholder_name': 'John Smith',
      'organization.director_name': 'Jane Doe',
      'organization.address_country_code': 'ESP',
      'organization.state_or_province': 'Madrid',
      'organization.city': 'Madrid',
      'organization.postal_code': '28013',
      'organization.website': 'https://acme-corp.example.com',
      'organization.email': 'compliance@acme-corp.example.com',
      'organization.phone': '+34911234567',
    });
    expect(org.files(), {
      'organization.photo_incorporation_doc': [1],
      'organization.photo_proof_address': [2],
    });
  });

  // documentation/sep/sep-09.md, "Financial Account Fields"
  test('adds the financial account of a person', () {
    final person = NaturalPersonKYCFields();
    person.firstName = 'John';
    final bankAccount = FinancialAccountKYCFields();
    bankAccount.bankName = 'First National Bank';
    bankAccount.bankAccountType = 'checking';
    bankAccount.bankAccountNumber = '123456789012';
    bankAccount.bankNumber = '021000021';
    bankAccount.bankBranchNumber = '001';
    bankAccount.bankPhoneNumber = '+12025551234';
    bankAccount.clabeNumber = '012345678901234567';
    bankAccount.cbuNumber = '0123456789012345678901';
    bankAccount.cbuAlias = 'john.doe.acme';
    bankAccount.mobileMoneyNumber = '+254712345678';
    bankAccount.mobileMoneyProvider = 'M-Pesa';
    bankAccount.cryptoAddress =
        'GBH4TZYZ4IRCPO44CBOLFUHULU2WGALXTAVESQA6432MBJMABBB4GIYI';
    bankAccount.externalTransferMemo = 'user-12345';
    person.financialAccountKYCFields = bankAccount;

    expect(person.fields(), {
      'first_name': 'John',
      'bank_name': 'First National Bank',
      'bank_account_type': 'checking',
      'bank_account_number': '123456789012',
      'bank_number': '021000021',
      'bank_branch_number': '001',
      'bank_phone_number': '+12025551234',
      'clabe_number': '012345678901234567',
      'cbu_number': '0123456789012345678901',
      'cbu_alias': 'john.doe.acme',
      'mobile_money_number': '+254712345678',
      'mobile_money_provider': 'M-Pesa',
      'crypto_address':
          'GBH4TZYZ4IRCPO44CBOLFUHULU2WGALXTAVESQA6432MBJMABBB4GIYI',
      'external_transfer_memo': 'user-12345',
    });
  });

  // documentation/sep/sep-09.md, "Card Fields"
  test('adds the card of a person', () {
    final person = NaturalPersonKYCFields();
    person.firstName = 'John';
    final card = CardKYCFields();
    card.number = '4111111111111111';
    card.expirationDate = '29-11';
    card.cvc = '123';
    card.holderName = 'JOHN DOE';
    card.network = 'Visa';
    card.address = '123 Main St\nApt 4B';
    card.city = 'New York';
    card.stateOrProvince = 'NY';
    card.postalCode = '10001';
    card.countryCode = 'US';
    card.token = 'tok_visa_4242';
    person.cardKYCFields = card;

    expect(person.fields(), {
      'first_name': 'John',
      'card.number': '4111111111111111',
      'card.expiration_date': '29-11',
      'card.cvc': '123',
      'card.holder_name': 'JOHN DOE',
      'card.network': 'Visa',
      'card.address': '123 Main St\nApt 4B',
      'card.city': 'New York',
      'card.state_or_province': 'NY',
      'card.postal_code': '10001',
      'card.country_code': 'US',
      'card.token': 'tok_visa_4242',
    });
  });

  // documentation/sep/sep-09.md, "Combining with Organizations"
  test('prefixes the financial account of an organization', () {
    final org = OrganizationKYCFields();
    org.name = 'Acme Corp';
    org.VATNumber = 'US12-3456789';
    final bankAccount = FinancialAccountKYCFields();
    bankAccount.bankName = 'Business Bank';
    bankAccount.bankAccountNumber = '9876543210';
    bankAccount.bankNumber = '021000021';
    org.financialAccountKYCFields = bankAccount;

    expect(org.fields(), {
      'organization.name': 'Acme Corp',
      'organization.VAT_number': 'US12-3456789',
      'organization.bank_name': 'Business Bank',
      'organization.bank_account_number': '9876543210',
      'organization.bank_number': '021000021',
    });
  });

  // documentation/sep/sep-09.md, "Using Field Key Constants"
  test('offers the field keys as constants', () {
    expect(NaturalPersonKYCFields.first_name_field_key, 'first_name');
    expect(NaturalPersonKYCFields.last_name_field_key, 'last_name');
    expect(NaturalPersonKYCFields.email_address_field_key, 'email_address');
    expect(NaturalPersonKYCFields.birth_date_field_key, 'birth_date');
    expect(
      NaturalPersonKYCFields.mobile_number_format_field_key,
      'mobile_number_format',
    );
    expect(NaturalPersonKYCFields.photo_id_front_file_key, 'photo_id_front');
    expect(NaturalPersonKYCFields.referral_id_field_key, 'referral_id');

    expect(OrganizationKYCFields.key_prefix, 'organization.');
    expect(OrganizationKYCFields.name_field_key, 'organization.name');
    expect(
      OrganizationKYCFields.VAT_number_field_key,
      'organization.VAT_number',
    );
    expect(
      OrganizationKYCFields.registration_number_field_key,
      'organization.registration_number',
    );

    expect(FinancialAccountKYCFields.bank_name_field_key, 'bank_name');
    expect(
      FinancialAccountKYCFields.bank_account_type_field_key,
      'bank_account_type',
    );
    expect(FinancialAccountKYCFields.clabe_number_field_key, 'clabe_number');
    expect(FinancialAccountKYCFields.cbu_number_field_key, 'cbu_number');
    expect(
      FinancialAccountKYCFields.mobile_money_number_field_key,
      'mobile_money_number',
    );
    expect(
      FinancialAccountKYCFields.external_transfer_memo_field_key,
      'external_transfer_memo',
    );
    expect(
      FinancialAccountKYCFields.crypto_address_field_key,
      'crypto_address',
    );

    expect(CardKYCFields.number_field_key, 'card.number');
    expect(CardKYCFields.expiration_date_field_key, 'card.expiration_date');
    expect(CardKYCFields.token_field_key, 'card.token');
    expect(CardKYCFields.holder_name_field_key, 'card.holder_name');
  });

  group('submits the fields to an anchor', () {
    const endpoint = 'PUT https://anchor.example.com/kyc/customer';
    late RecordingClient client;

    setUp(() => client = RecordingClient());

    Future<PutCustomerInfoResponse> submit() {
      final person = NaturalPersonKYCFields();
      person.firstName = 'John';
      person.lastName = 'Doe';
      person.emailAddress = 'john@example.com';
      final kyc = StandardKYCFields();
      kyc.naturalPersonKYCFields = person;
      final kycService = KYCService(
        'https://anchor.example.com/kyc',
        httpClient: client,
      );
      final request = PutCustomerInfoRequest();
      request.jwt = jwtToken;
      request.kycFields = kyc;
      return kycService.putCustomerInfo(request);
    }

    // documentation/sep/sep-09.md, "Integration with SEP-12"
    test('and gets the ID of the customer', () async {
      client.answer(endpoint, '{"id": "customer-123"}', status: 202);

      final response = await submit();

      expect(response.id, 'customer-123');
      expectAuthorizedRequests(client, jwtToken, [endpoint]);
      final request = client.requests.single;
      expect(
        request.headers['content-type'],
        startsWith('multipart/form-data; boundary='),
      );
      expect(request.multipartFields, {
        'first_name': 'John',
        'last_name': 'Doe',
        'email_address': 'john@example.com',
      });
    });

    // documentation/sep/sep-09.md, "Error Handling"
    test('and throws when the anchor refuses them', () async {
      client.answer(endpoint, '{"error": "invalid field"}', status: 400);

      await expectLater(
        submit(),
        throwsA(
          isA<ErrorResponse>()
              .having((e) => e.code, 'code', 400)
              .having((e) => e.body, 'body', '{"error": "invalid field"}'),
        ),
      );
      expect(client.endpoints, [endpoint]);
    });
  });
}
