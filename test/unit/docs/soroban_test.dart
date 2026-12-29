import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../tests_util.dart';
import 'soroban_support.dart';

const alice = 'GAB2CB576PHBBPQ5ODORRZ2LYCMWPZGWGCN2KDK7DXOIMZASKUY3QZ6Q';
const bob = 'GBMYYYOUQTENJ7DBSKCVRIOHINC2JJZVQX7B4WOQL4KNLRZEVK6TRNG7';
const tokenA = 'CCTHWH6DJQY6N2HSPVOFNKFT3FBM4MFBVEXXOAQ6UOS7BTML4JDRSXQP';
const tokenB = 'CAGRIGZCFEYDOPSFJRJVUYLIN53H3BELSKM2BJ5OWW6MHSWR3DP6MACS';
const swapContract = 'CA3D5KRYM6CB7OWQ6TWYRR3Z4T7GNZLKERYNZGGA5SOAOPIFY6YQGAXE';
const latestLedger = 1400000;

final aliceKeyPair = KeyPair.fromSecretSeed(
  'SAAACAQDAQCQMBYIBEFAWDANBYHRAEISCMKBKFQXDAMRUGY4DUPB6NKI',
);
final bobKeyPair = KeyPair.fromSecretSeed(
  'SDJRWLCGLROL365KUWQG7OAAYHBNCNV7TJ7LG2GW5663XVZED6YU7HXB',
);

/// The unsigned entry with which alice authorizes a call of `swap`.
SorobanAuthorizationEntry swapEntry() => SorobanAuthorizationEntry(
  SorobanCredentials.forAddressV2(
    SorobanAddressCredentials(
      Address.forAccountId(alice),
      BigInt.from(1234),
      0,
      XdrSCVal.forVoid(),
    ),
  ),
  SorobanAuthorizedInvocation(
    SorobanAuthorizedFunction.forContractFunction(
      Address.forContractId(swapContract),
      'swap',
      [],
    ),
  ),
);

/// Compares the XDR-JSON of each value with the expected tree.
void expectValues(Map<XdrSCVal, Object?> values) =>
    values.forEach((value, json) => expect(value.toXdrJsonValue(), json));

void main() {
  // documentation/soroban.md, "Opening a SAC Client"
  test('opens a Stellar Asset Contract by asset and by contract ID', () {
    const xlmContract =
        'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
    const rpcUrl = 'https://soroban-testnet.stellar.org:443';

    final byAsset = SACClient.forAsset(
      asset: Asset.NATIVE,
      sourceAccountKeyPair: aliceKeyPair,
      network: Network.TESTNET,
      rpcUrl: rpcUrl,
    );
    final byId = SACClient.forContractId(
      contractId: xlmContract,
      sourceAccountKeyPair: aliceKeyPair,
      network: Network.TESTNET,
      rpcUrl: rpcUrl,
    );

    expect(byAsset.contractId, xlmContract);
    expect(byId.contractId, xlmContract);
    expect(Asset.NATIVE.contractId(Network.TESTNET), xlmContract);
  });

  // documentation/soroban.md, "Deriving a Contract Id Before Deploying"
  test('derives the contract ID from deployer, salt and network', () {
    expect(
      Address.deriveContractId(
        deployer: Address.forAccountId(alice),
        salt: Uint8List.fromList(List.generate(32, (index) => index)),
        network: Network.TESTNET,
      ),
      'CDRCMGB5SIRBWOTNP3Z2R6DGNS7YU6NCFAET2EJDPGILFSFSKI76LFDD',
    );
  });

  // documentation/soroban.md, "Delegated Authorization"
  test('signs an entry with the account and a delegate', () async {
    final server = sorobanServerWith(latestLedgerAnswer(latestLedger));

    final latest = await server.getLatestLedger();
    final delegated = SorobanAuthorizationEntry.withDelegates(swapEntry(), [
      SorobanDelegateDescriptor(bob),
    ], latest.sequence! + 100);
    delegated.sign(aliceKeyPair, Network.TESTNET);
    delegated.sign(bobKeyPair, Network.TESTNET, forAddress: bob);

    final credentials = delegated.credentials.addressWithDelegatesCredentials!;
    final topLevel = delegated.credentials.innerAddressCredentials!;
    final payload = signaturePayload(delegated, Network.TESTNET);
    expect(topLevel.nonce, BigInt.from(1234));
    expect(topLevel.signatureExpirationLedger, latestLedger + 100);
    expect(signersOf(topLevel.signature, payload), [alice]);
    expect(signersOf(credentials.delegates.single.signature, payload), [bob]);
  });

  // documentation/soroban.md, "Direct Authorization Signing"
  test('signs the entries of a simulation', () async {
    Future<void> signSimulatedAuth(
      SorobanServer server,
      SimulateTransactionResponse simResponse,
      Transaction tx,
      KeyPair signerKeyPair,
    ) async {
      final auth = simResponse.sorobanAuth;
      final latestLedger = await server.getLatestLedger();
      if (auth != null) {
        for (final entry in auth) {
          entry.credentials.innerAddressCredentials?.signatureExpirationLedger =
              latestLedger.sequence! + 10;
          entry.sign(signerKeyPair, Network.TESTNET);
        }
      }
      tx.setSorobanAuth(auth);
    }

    final simulation = SimulateTransactionResponse.fromJson({
      'result': {
        'latestLedger': latestLedger,
        'minResourceFee': '0',
        'results': [
          {
            'auth': [swapEntry().toBase64EncodedXdrString()],
            'xdr': XdrSCVal.forVoid().toBase64EncodedXdrString(),
          },
        ],
      },
    });
    final operation = InvokeHostFuncOpBuilder(
      InvokeContractHostFunction(swapContract, 'swap', arguments: []),
    ).build();
    final transaction = TransactionBuilder(
      Account(alice, BigInt.one),
    ).addOperation(operation).build();

    await signSimulatedAuth(
      sorobanServerWith(latestLedgerAnswer(latestLedger)),
      simulation,
      transaction,
      aliceKeyPair,
    );

    final entry = operation.auth.single;
    final credentials = entry.credentials.innerAddressCredentials!;
    expect(credentials.signatureExpirationLedger, latestLedger + 10);
    expect(
      signersOf(
        credentials.signature,
        signaturePayload(entry, Network.TESTNET),
      ),
      [alice],
    );
  });

  // documentation/soroban.md, "Primitives", "Big Integers (128/256-bit)",
  // "Collections"
  test('creates contract values', () {
    expectValues({
      XdrSCVal.forBool(true): {'bool': true},
      XdrSCVal.forU32(42): {'u32': 42},
      XdrSCVal.forI32(-42): {'i32': -42},
      XdrSCVal.forU64(BigInt.from(1000000)): {'u64': '1000000'},
      XdrSCVal.forI64(BigInt.from(-1000000)): {'i64': '-1000000'},
      XdrSCVal.forString('Hello'): {'string': 'Hello'},
      XdrSCVal.forSymbol('transfer'): {'symbol': 'transfer'},
      XdrSCVal.forBytes(Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF])): {
        'bytes': 'deadbeef',
      },
      XdrSCVal.forVoid(): 'void',
      XdrSCVal.forI128BigInt(
        BigInt.parse('-170141183460469231731687303715884105728'),
      ): {
        'i128': '-170141183460469231731687303715884105728',
      },
      XdrSCVal.forU256BigInt(BigInt.two.pow(200)): {
        'u256': '${BigInt.two.pow(200)}',
      },
      XdrSCVal.forI256BigInt(-BigInt.two.pow(200)): {
        'i256': '-${BigInt.two.pow(200)}',
      },
      XdrSCVal.forI128BigInt(BigInt.from(42)): {'i128': '42'},
      XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(1000)): {'i128': '1000'},
      XdrSCVal.forVec([XdrSCVal.forSymbol('a'), XdrSCVal.forSymbol('b')]): {
        'vec': [
          {'symbol': 'a'},
          {'symbol': 'b'},
        ],
      },
      XdrSCVal.forMap([
        XdrSCMapEntry(XdrSCVal.forSymbol('age'), XdrSCVal.forU32(30)),
        XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('Alice')),
      ]): {
        'map': [
          {
            'key': {'symbol': 'age'},
            'val': {'u32': 30},
          },
          {
            'key': {'symbol': 'name'},
            'val': {'string': 'Alice'},
          },
        ],
      },
    });
    expect(
      XdrSCVal.forU128BigInt(
        BigInt.parse('340282366920938463463374607431768211455'),
      ).toBase64EncodedXdrString(),
      'AAAACf////////////////////8=',
    );
  });

  // documentation/soroban.md, "Addresses"
  test('creates address values', () {
    const muxedContract =
        'WA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAAAWWC';

    final muxed = Address.forMuxedContract(
      contractId: 'CA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUWDA',
      id: BigInt.zero,
    );

    expect(muxed.muxedContractId, muxedContract);
    expectValues({
      XdrSCVal.forAccountAddress(alice): {'address': alice},
      XdrSCVal.forContractAddress(tokenA): {'address': tokenA},
      XdrSCVal.forMuxedContractAddress(muxedContract): {
        'address': muxedContract,
      },
      Address.forMuxedContractId(muxedContract).toXdrSCVal(): {
        'address': muxedContract,
      },
      Address.forAccountId(alice).toXdrSCVal(): {'address': alice},
    });
  });

  // documentation/soroban.md, "Using ContractSpec"
  test('converts function arguments with the contract specification', () async {
    final contract = SorobanContractParser.parseContractByteCode(
      await loadContractCode('test/wasm/soroban_atomic_swap_contract.wasm'),
    );
    final spec = ContractSpec(contract.specEntries);

    final arguments = spec.funcArgsToXdrSCValues('swap', {
      'a': alice,
      'b': bob,
      'token_a': tokenA,
      'token_b': tokenB,
      'amount_a': 1000,
      'min_b_for_a': 950,
      'amount_b': 500,
      'min_a_for_b': 450,
    });

    expect(
      [for (final argument in arguments) argument.toXdrJsonValue()],
      [
        {'address': alice},
        {'address': bob},
        {'address': tokenA},
        {'address': tokenB},
        {'i128': '1000'},
        {'i128': '950'},
        {'i128': '500'},
        {'i128': '450'},
      ],
    );
    expect(spec.funcs().map((function) => function.name), contains('swap'));
    expect(spec.getFunc('swap')!.name, 'swap');
    expect(spec.findEntry('myUnion'), isNull);
  });

  // documentation/soroban.md, "Void and Option (Nullable)",
  // "Vectors with Element Type", "Maps with Key/Value Types", "Tuples",
  // "Bytes and BytesN"
  test('converts native values with a type definition', () {
    final spec = ContractSpec([]);
    final option = XdrSCSpecTypeDef.forOption(
      XdrSCSpecTypeOption(XdrSCSpecTypeDef.forString()),
    );

    expectValues({
      spec.nativeToXdrSCVal(null, XdrSCSpecTypeDef.forVoid()): 'void',
      spec.nativeToXdrSCVal('a string', option): {'string': 'a string'},
      spec.nativeToXdrSCVal(null, option): 'void',
      spec.nativeToXdrSCVal(
        ['a', 'b', 'c'],
        XdrSCSpecTypeDef.forVec(XdrSCSpecTypeVec(XdrSCSpecTypeDef.forSymbol())),
      ): {
        'vec': [
          {'symbol': 'a'},
          {'symbol': 'b'},
          {'symbol': 'c'},
        ],
      },
      spec.nativeToXdrSCVal(
        {'alice': alice, 'bob': bob},
        XdrSCSpecTypeDef.forMap(
          XdrSCSpecTypeMap(
            XdrSCSpecTypeDef.forString(),
            XdrSCSpecTypeDef.forAddress(),
          ),
        ),
      ): {
        'map': [
          {
            'key': {'string': 'alice'},
            'val': {'address': alice},
          },
          {
            'key': {'string': 'bob'},
            'val': {'address': bob},
          },
        ],
      },
      spec.nativeToXdrSCVal(
        ['hello', true, 42],
        XdrSCSpecTypeDef.forTuple(
          XdrSCSpecTypeTuple([
            XdrSCSpecTypeDef.forString(),
            XdrSCSpecTypeDef.forBool(),
            XdrSCSpecTypeDef.forU32(),
          ]),
        ),
      ): {
        'vec': [
          {'string': 'hello'},
          {'bool': true},
          {'u32': 42},
        ],
      },
      spec.nativeToXdrSCVal(Uint8List(32), XdrSCSpecTypeDef.forBytes()): {
        'bytes': '00' * 32,
      },
      spec.nativeToXdrSCVal(
        Uint8List(32),
        XdrSCSpecTypeDef.forBytesN(XdrSCSpecTypeBytesN(XdrUint32(32))),
      ): {
        'bytes': '00' * 32,
      },
    });
  });

  // documentation/soroban.md, "User-Defined Types (Enum, Struct, Union)"
  test('converts enums, structs and unions of the contract', () {
    final spec = ContractSpec([
      for (final entry in [
        '{"udt_enum_v0":{"doc":"","lib":"","name":"MyEnum","cases":['
            '{"doc":"","name":"Second","value":2}]}}',
        '{"udt_struct_v0":{"doc":"","lib":"","name":"MyStruct","fields":['
            '{"doc":"","name":"field1","type":"u32"},'
            '{"doc":"","name":"field2","type":"string"},'
            '{"doc":"","name":"field3","type":"bool"}]}}',
        '{"udt_union_v0":{"doc":"","lib":"","name":"MyUnion","cases":['
            '{"void_v0":{"doc":"","name":"voidCase"}},'
            '{"tuple_v0":{"doc":"","name":"tupleCase","type":["string","u32"]}}'
            ']}}',
      ])
        XdrSCSpecEntry.fromXdrJson(entry),
    ]);
    XdrSCSpecTypeDef type(String name) =>
        XdrSCSpecTypeDef.forUdt(XdrSCSpecTypeUDT(name));

    expectValues({
      spec.nativeToXdrSCVal(2, type('MyEnum')): {'u32': 2},
      spec.nativeToXdrSCVal({
        'field1': 100,
        'field2': 'hello',
        'field3': true,
      }, type('MyStruct')): {
        'map': [
          {
            'key': {'symbol': 'field1'},
            'val': {'u32': 100},
          },
          {
            'key': {'symbol': 'field2'},
            'val': {'string': 'hello'},
          },
          {
            'key': {'symbol': 'field3'},
            'val': {'bool': true},
          },
        ],
      },
      spec.nativeToXdrSCVal(NativeUnionVal('voidCase'), type('MyUnion')): {
        'vec': [
          {'symbol': 'voidCase'},
        ],
      },
      spec.nativeToXdrSCVal(
        NativeUnionVal('tupleCase', values: ['hello', 42]),
        type('MyUnion'),
      ): {
        'vec': [
          {'symbol': 'tupleCase'},
          {'string': 'hello'},
          {'u32': 42},
        ],
      },
    });
  });

  // documentation/soroban.md, "Converting to Native Dart Values"
  test('converts contract values to native values', () {
    final map = XdrSCVal.forMap([
      XdrSCMapEntry(XdrSCVal.forSymbol('age'), XdrSCVal.forU32(30)),
      XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('Alice')),
    ]);
    final mapWithVecKey = XdrSCVal.forMap([
      XdrSCMapEntry(
        XdrSCVal.forVec([XdrSCVal.forBool(true)]),
        XdrSCVal.forU32(1),
      ),
    ]);
    final maxU64 = BigInt.parse('18446744073709551615');

    expect(XdrSCVal.forBool(true).toNative(), true);
    expect(XdrSCVal.forU32(42).toNative(), 42);
    expect(XdrSCVal.forU64(maxU64).toNative(), maxU64);
    expect(map.toNative(), {'age': 30, 'name': 'Alice'});
    expect((map.toNative() as Map).keys, ['age', 'name']);
    expect(mapWithVecKey.toNative(), same(mapWithVecKey));
  });

  // documentation/soroban.md, "Parse from Bytecode"
  test('reads the specification and the metadata from the bytecode', () async {
    final contract = SorobanContractParser.parseContractByteCode(
      await loadContractCode('test/wasm/soroban_hello_world_contract.wasm'),
    );

    final function = contract.specEntries.single.functionV0!;
    expect(function.name, 'hello');
    expect(function.inputs.single.name, 'to');
    expect(contract.metaEntries, {
      'rsver': '1.74.1',
      'rssdkver': '20.0.0#822ce6cc3e461ccc925275b472d77b6ca35b2cd9',
    });
    expect(contract.supportedSeps, isEmpty);
  });
}
