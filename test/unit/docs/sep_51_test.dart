import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Matches a rejection whose message contains [message].
Matcher refusedWith(String message) => throwsA(
  isA<FormatException>().having((e) => e.message, 'message', contains(message)),
);

void main() {
  // documentation/sep/sep-51.md, "Quick example"
  test('renders a transaction envelope and reads it back', () {
    const envelopeBase64 =
        'AAAAAgAAAADmmSZkwY3163TMouB2TY8MljqXw2IxVYTGyvDrR6YtAAAqmmQAABpuAAAAAQAAAAAAAAAAAAAAAQAAAAAAAAAYAAAAAQAAAAEAAAAAAAAAAQAAAAAAAAABAAAAAAAAAAAAAAABAAAABgAAAAHXkotywnA8z+r365/0701QSlWouXn8m0UOoshCtNHOYQAAABQAAAABAAI9fQAAAAAAAAD4AAAAAAAqmgAAAAABR6YtAAAAAEArDtxbqUI+CsdkRmV0lFhVt0wyB7fyrmmkM6Fr35wpPcK8WKcXeKTl4BQ+akE14MZtpaea9LMdhXopaW3pJA0E';

    final json = XdrTransactionEnvelope.fromBase64EncodedXdrString(
      envelopeBase64,
    ).toXdrJson();

    expect(
      json,
      '{"tx":{"tx":{"source_account":'
      '"GDTJSJTEYGG7L23UZSROA5SNR4GJMOUXYNRDCVMEY3FPB22HUYWQBZIA",'
      '"fee":2792036,"seq_num":"29059748724737","cond":"none",'
      '"memo":"none","operations":[{"source_account":null,'
      '"body":{"invoke_host_function":{"host_function":'
      '{"create_contract":{"contract_id_preimage":{"asset":"native"},'
      '"executable":"stellar_asset"}},"auth":[]}}}],'
      '"ext":{"v1":{"ext":"v0","resources":{"footprint":'
      '{"read_only":[],"read_write":[{"contract_data":{"contract":'
      '"CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC",'
      '"key":"ledger_key_contract_instance","durability":"persistent"}}]},'
      '"instructions":146813,"disk_read_bytes":0,"write_bytes":248},'
      '"resource_fee":"2791936"}}},"signatures":[{"hint":"47a62d00",'
      '"signature":"2b0edc5ba9423e0ac764466574945855b74c3207b7f2ae69a433'
      'a16bdf9c293dc2bc58a71778a4e5e0143e6a4135e0c66da5a79af4b31d857a2969'
      '6de9240d04"}]}}',
    );
    expect(
      XdrTransactionEnvelope.fromXdrJson(json).toBase64EncodedXdrString(),
      envelopeBase64,
    );
  });

  // documentation/sep/sep-51.md, "The four members"
  test('converts to and from text and tree', () {
    final memo = XdrMemo.fromBase64EncodedXdrString('AAAAAQAAAAVoZWxsbwAAAA==');

    final document = memo.toXdrJson();
    final tree = memo.toXdrJsonValue();

    expect(document, '{"text":"hello"}');
    expect(tree, {'text': 'hello'});
    expect(XdrMemo.fromXdrJson(document).text, 'hello');
    expect(XdrMemo.fromXdrJsonValue(tree).text, 'hello');
  });

  // documentation/sep/sep-51.md, "Booleans"
  test('renders booleans and accepts nothing else for them', () {
    final flag = XdrSCVal.fromXdrJson('{"bool":true}');
    final event = XdrDiagnosticEvent.fromBase64EncodedXdrString(
      'AAAAAQAAAAAAAAAAAAAAAgAAAAAAAAAAAAAAAQ==',
    );

    expect(flag.b, isTrue);
    expect(flag.toXdrJson(), '{"bool":true}');
    expect(XdrSCVal.forBool(false).toXdrJson(), '{"bool":false}');
    expect(
      event.toXdrJson(),
      startsWith('{"in_successful_contract_call":true,"event":{'),
    );
    expect(
      () => XdrSCVal.fromXdrJson('{"bool":"true"}'),
      refusedWith('expects a boolean but found "true"'),
    );
    expect(
      () => XdrSCVal.fromXdrJson('{"bool":1}'),
      refusedWith('expects a boolean but found 1'),
    );
  });

  // documentation/sep/sep-51.md, "Integers"
  test('renders 32-bit integers as numbers and 64-bit ones as strings', () {
    const ledgerBounds = '{"min_ledger":1,"max_ledger":2}';
    const timeBounds = '{"min_time":"0","max_time":"1735689600"}';

    final ledgers = XdrLedgerBounds.fromXdrJson(ledgerBounds);
    final times = XdrTimeBounds.fromXdrJson(timeBounds);
    final max = XdrUint64.fromXdrJson('"18446744073709551615"');

    expect(ledgers.minLedger.uint32, 1);
    expect(ledgers.toXdrJson(), ledgerBounds);
    expect(times.maxTime.uint64, BigInt.from(1735689600));
    expect(times.toXdrJson(), timeBounds);
    expect(max.uint64, BigInt.parse('18446744073709551615'));
    expect(max.toXdrJson(), '"18446744073709551615"');
    expect(
      () => XdrLedgerBounds.fromXdrJson('{"min_ledger":"1","max_ledger":2}'),
      refusedWith('expects a JSON number but found "1"'),
    );
  });

  // documentation/sep/sep-51.md, "Opaque data and text"
  test('renders opaque data as hex and escapes text', () {
    const manageData = r'{"data_name":"caf\\xc3\\xa9","data_value":null}';

    final hint = XdrSignatureHint.fromBase64EncodedXdrString('YWJjZA==');
    final memo = XdrMemo.fromBase64EncodedXdrString('AAAAAQAAAAh0YWIJaGVyZQ==');
    final operation = XdrManageDataOp.fromXdrJson(manageData);

    expect(hint.toXdrJson(), '"61626364"');
    expect(XdrDataValue.fromXdrJson('"deadbeef"').toXdrJson(), '"deadbeef"');
    expect(
      XdrDataValue.fromXdrJson('""').toBase64EncodedXdrString(),
      'AAAAAA==',
    );
    expect(memo.toXdrJson(), r'{"text":"tab\\there"}');
    expect(operation.dataName.string64, 'café');
    expect(operation.toXdrJson(), manageData);
  });

  // documentation/sep/sep-51.md, "Opaque data and text"
  test('requires five bytes in a twelve-byte asset code', () {
    XdrAssetAlphaNum12 read(String code) => XdrAssetAlphaNum12.fromXdrJson(
      '{"asset_code":"$code",'
      '"issuer":"GAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQTCQKRMFYYDENBWHA5DYPSABOV"}',
    );

    expect(
      () => read('ABC'),
      refusedWith(
        'XDR-JSON XdrAssetAlphaNum12 key "asset_code" holds 3 bytes, fewer than the minimum of 5; a shorter code is written with escaped NUL padding',
      ),
    );
    expect(
      (read(r'ABC\\0\\0').toXdrJsonValue() as Map)['asset_code'],
      r'ABC\0\0',
    );
  });

  // documentation/sep/sep-51.md, "Unions: a void arm is not an absent value"
  test('keeps a void arm, an absent value and an empty one apart', () {
    final absentVec = XdrSCVal.fromXdrJson('{"vec":null}');
    final emptyVec = XdrSCVal.fromXdrJson('{"vec":[]}');

    expect(
      XdrSCVal.fromXdrJson('"void"').toBase64EncodedXdrString(),
      'AAAAAQ==',
    );
    expect(absentVec.toBase64EncodedXdrString(), 'AAAAEAAAAAA=');
    expect(absentVec.vec, isNull);
    expect(emptyVec.toBase64EncodedXdrString(), 'AAAAEAAAAAEAAAAA');
    expect(emptyVec.vec, isEmpty);
    expect(
      () => XdrSCVal.fromXdrJson('"vec"'),
      refusedWith('XDR-JSON XdrSCVal has no arm named "vec"'),
    );
  });

  // documentation/sep/sep-51.md, "Structs"
  test('requires every declared key and accepts type_ for type', () {
    const body = '"body":{"v0":{"topics":[],"data":"void"}}}';
    const declared = '{"ext":"v0","contract_id":null,"type":"system",$body';

    final event = XdrContractEvent.fromBase64EncodedXdrString(
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB',
    );
    final aliased = XdrContractEvent.fromXdrJson(
      '{"ext":"v0","contract_id":null,"type_":"system",$body',
    );

    expect(event.toXdrJson(), declared);
    expect(aliased.toXdrJson(), declared);
    expect(
      () => XdrContractEvent.fromXdrJson('{"ext":"v0","type":"system",$body'),
      refusedWith('is missing the required key "contract_id"'),
    );
    expect(
      () => XdrContractEvent.fromXdrJson(
        '{"ext":"v0","contract_id":null,"type":"system","type_":"system",$body',
      ),
      refusedWith('carries both "type" and its accepted alias "type_"'),
    );
  });

  // documentation/sep/sep-51.md, "Optional values"
  test('keeps the position of null elements', () {
    final sponsors = XdrAccountEntryV2.fromXdrJson(
      '{"num_sponsored":0,"num_sponsoring":1,'
      '"signer_sponsoring_i_ds":[null],"ext":"v0"}',
    );
    final mixed = XdrAccountEntryV2.fromXdrJson(
      '{"num_sponsored":2,"num_sponsoring":3,"signer_sponsoring_i_ds":'
      '["GAAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQDZ7H",null,'
      '"GBRPYHIL2CI3FNQ4BXLFMNDLFJUNPU2HY3ZMFSHONUCEOASW7QC7OX2H"],'
      '"ext":"v0"}',
    );

    expect(sponsors.signerSponsoringIDs, [null]);
    expect(sponsors.toBase64EncodedXdrString(), 'AAAAAAAAAAEAAAABAAAAAAAAAAA=');
    expect(mixed.signerSponsoringIDs, [isNotNull, isNull, isNotNull]);
  });

  // documentation/sep/sep-51.md, "The `$schema` property"
  test(r'accepts the $schema property and does not emit it', () {
    const asset =
        '"credit_alphanum4":{"asset_code":"ABCD","issuer":'
        '"GAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAWHF"}}';

    expect(
      XdrAsset.fromXdrJson(
        '{"\$schema":"https://stellar.org/schema/xdr-json/main/Asset.json",'
        '$asset',
      ).toXdrJson(),
      '{$asset',
    );
  });

  // documentation/sep/sep-51.md, "Comparing documents"
  test('emits one text for documents with the same value', () {
    const canonical = '{"text":"hello"}';

    expect(XdrMemo.fromXdrJson(canonical).toXdrJson(), canonical);
    expect(XdrMemo.fromXdrJson('{ "text" : "hello" }').toXdrJson(), canonical);
    expect(
      XdrTimeBounds.fromXdrJson('{"max_time":"1","min_time":"0"}').toXdrJson(),
      '{"min_time":"0","max_time":"1"}',
    );
  });

  // documentation/sep/sep-51.md, "Input strictness",
  // "Undeclared keys are refused", "Error handling"
  test('refuses a document that is not canonical', () {
    final refusals = <void Function(), String>{
      () => XdrDataValue.fromXdrJson('"DEADBEEF"'):
          'expects lowercase hexadecimal digits',
      () => XdrDataValue.fromXdrJson('"deadbee"'):
          'has an odd number of hexadecimal digits',
      () => XdrTimeBounds.fromXdrJson('{"min_time":"007","max_time":"0"}'):
          'expects a base-10 uint64 string but found "007"',
      () => XdrTimeBounds.fromXdrJson(
        '{"min_time":"1","min_time":"2","max_time":"3"}',
      ): 'repeats the object key "min_time"',
      () => XdrTimeBounds.fromXdrJson(
        '{"min_time":"0","max_time":"1","foo":2}',
      ): 'XDR-JSON XdrTimeBounds has the unknown key "foo"',
      () => XdrTimeBounds.fromXdrJson(
        '{"min_time":"0","max_time":"1","zeta":2,"alpha":3}',
      ): 'XDR-JSON XdrTimeBounds has the unknown keys "alpha", "zeta"',
      () => XdrTimeBounds.fromXdrJson('{"min_time":"0"}'):
          'XDR-JSON XdrTimeBounds is missing the required key "max_time"',
    };

    refusals.forEach((read, message) => expect(read, refusedWith(message)));
    expect(() => XdrTimeBounds.fromXdrJson('{'), throwsFormatException);
  });

  // documentation/sep/sep-51.md, "Input strictness"
  test('refuses more than 128 nested containers', () {
    expect(XdrJsonHelper.maxDepth, 128);
    expect(
      () => XdrClaimPredicate.fromXdrJson(
        '${'{"not":' * 129}"unconditional"${'}' * 129}',
      ),
      refusedWith(
        'XDR-JSON XdrClaimPredicate nests JSON containers more than 128 deep',
      ),
    );
  });

  // documentation/sep/sep-51.md, "Most text members carry UTF-8 only"
  test('refuses bytes that are not UTF-8 in a text member', () {
    expect(
      () => XdrManageDataOp.fromXdrJson(
        r'{"data_name":"\\xc3","data_value":null}',
      ),
      refusedWith('resolves to bytes that are not valid UTF-8'),
    );
    expect(XdrDataValue.fromXdrJson('"c3"').toXdrJson(), '"c3"');
  });

  // documentation/sep/sep-51.md, "A standalone 64-bit value renders as a
  // string", "Inline fixed-length opaque renders as hexadecimal"
  test('follows the specification where the reference departs from it', () {
    final number = XdrInt64.fromXdrJson('"-1"');

    expect(number.toXdrJson(), '"-1"');
    expect(number.toBase64EncodedXdrString(), '//////////8=');
    expect(
      XdrPeerAddress.fromBase64EncodedXdrString(
        'AAAAAH8AAAEAAC1pAAAAAw==',
      ).toXdrJson(),
      '{"ip":{"i_pv4":"7f000001"},"port":11625,"num_failures":3}',
    );
    expect(
      XdrShortHashSeed.fromBase64EncodedXdrString(
        'AQIDBAUGBwgJCgsMDQ4PEA==',
      ).toXdrJson(),
      '{"seed":"0102030405060708090a0b0c0d0e0f10"}',
    );
  });

  // documentation/sep/sep-51.md, "A zero-length signed payload is refused"
  test('refuses a signed payload without bytes in both directions', () {
    expect(
      () => XdrSignerKey.fromXdrJson(
        '"PAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAED2A"',
      ),
      refusedWith(
        'XDR-JSON XdrSignedPayload holds a malformed strkey: "PAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA..." (Encoded string must be 69 to 165 characters, got 63)',
      ),
    );
    expect(
      () => XdrSignedPayload(
        XdrUint256(Uint8List(32)),
        XdrDataValue(Uint8List(0)),
      ).toXdrJson(),
      refusedWith(
        'XDR-JSON XdrSignedPayload carries an empty payload, which has no strkey rendering',
      ),
    );
  });

  // documentation/sep/sep-51.md, "A JSON number is accepted for a 64-bit field
  // only below 2^53"
  test('reads a 64-bit field from a number that is exact', () {
    final bounds = XdrTimeBounds.fromXdrJson(
      '{"min_time":9007199254740992,"max_time":0}',
    );

    expect(bounds.minTime.uint64, BigInt.from(9007199254740992));
    expect(
      bounds.toXdrJson(),
      '{"min_time":"9007199254740992","max_time":"0"}',
    );
    expect(
      () => XdrTimeBounds.fromXdrJson(
        '{"min_time":9007199254740994,"max_time":0}',
      ),
      refusedWith('which a JSON number cannot carry exactly'),
    );
  });
}
