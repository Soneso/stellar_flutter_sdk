// Copyright 2025 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import '../tests_util.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  final sorobanServer = SorobanServer('https://soroban-testnet.stellar.org');

  group('SEP-45 Integration Tests', () {
    test('testWithStellarTestAnchor', () async {
      const rpcUrl = 'https://soroban-testnet.stellar.org';

      // Step 1: Create and fund test account
      final sourceKeyPair = KeyPair.random();

      await fundTestAccountAndAwaitVisibility(
        sourceKeyPair.accountId,
        rpc: sorobanServer,
      );

      // Step 2: Create signer keypair (used for both constructor and authentication)
      final signerKeyPair = KeyPair.random();

      // Step 3: Load wasm file
      final contractCode = await loadContractCode(
        'test/wasm/sep_45_account.wasm',
      );

      // Step 4: Install (upload) WASM using SorobanClient
      final installRequest = InstallRequest(
        wasmBytes: contractCode,
        sourceAccountKeyPair: sourceKeyPair,
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        server: sorobanServer,
      );
      final wasmHash = await SorobanClient.install(
        installRequest: installRequest,
      );

      // Step 5: Build constructor arguments
      final adminAddress = Address.forAccountId(
        sourceKeyPair.accountId,
      ).toXdrSCVal();
      final signerPublicKey = XdrSCVal.forBytes(signerKeyPair.publicKey);
      final constructorArgs = [adminAddress, signerPublicKey];

      // Step 6: Deploy contract using SorobanClient
      final deployRequest = DeployRequest(
        sourceAccountKeyPair: sourceKeyPair,
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        wasmHash: wasmHash,
        constructorArgs: constructorArgs,
        server: sorobanServer,
      );
      final client = await SorobanClient.deploy(deployRequest: deployRequest);
      final contractId = client.getContractId();

      // Verify contract ID format
      expect(contractId.startsWith('C'), isTrue);
      expect(contractId.length, equals(56));

      // Step 6: Test SEP-45 authentication with deployed contract
      final webAuth = await WebAuthForContracts.fromDomain(
        'testanchor.stellar.org',
        Network.TESTNET,
      );

      final jwt = await webAuth.jwtToken(contractId, [signerKeyPair]);

      expect(jwt, isNotEmpty);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('testWithStellarTestAnchorAndClientDomain', () async {
      const rpcUrl = 'https://soroban-testnet.stellar.org';

      // Step 1: Create and fund test account
      final sourceKeyPair = KeyPair.random();

      await fundTestAccountAndAwaitVisibility(
        sourceKeyPair.accountId,
        rpc: sorobanServer,
      );

      // Step 2: Create signer keypair (used for both constructor and authentication)
      final signerKeyPair = KeyPair.random();

      // Step 3: Load wasm file
      final contractCode = await loadContractCode(
        'test/wasm/sep_45_account.wasm',
      );

      // Step 4: Install (upload) WASM using SorobanClient
      final installRequest = InstallRequest(
        wasmBytes: contractCode,
        sourceAccountKeyPair: sourceKeyPair,
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        server: sorobanServer,
      );
      final wasmHash = await SorobanClient.install(
        installRequest: installRequest,
      );

      // Step 5: Build constructor arguments
      final adminAddress = Address.forAccountId(
        sourceKeyPair.accountId,
      ).toXdrSCVal();
      final signerPublicKey = XdrSCVal.forBytes(signerKeyPair.publicKey);
      final constructorArgs = [adminAddress, signerPublicKey];

      // Step 6: Deploy contract using SorobanClient
      final deployRequest = DeployRequest(
        sourceAccountKeyPair: sourceKeyPair,
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        wasmHash: wasmHash,
        constructorArgs: constructorArgs,
        server: sorobanServer,
      );
      final client = await SorobanClient.deploy(deployRequest: deployRequest);
      final contractId = client.getContractId();

      // Verify contract ID format
      expect(contractId.startsWith('C'), isTrue);
      expect(contractId.length, equals(56));

      // Step 7: Test SEP-45 authentication with deployed contract and client domain
      final webAuth = await WebAuthForContracts.fromDomain(
        'testanchor.stellar.org',
        Network.TESTNET,
      );

      // Client domain configuration
      // Remote signer: https://github.com/Soneso/go-server-signer
      const clientDomain = 'testsigner.stellargate.com';
      const remoteSigningUrl = 'https://testsigner.stellargate.com/sign-sep-45';
      const bearerToken =
          '7b23fe8428e7fb9b3335ed36c39fb5649d3cd7361af8bf88c2554d62e8ca3017';

      // Track callback invocation
      var callbackInvoked = false;

      // Create callback that calls the remote signing server (single entry API)
      Future<SorobanAuthorizationEntry> signingCallback(
        SorobanAuthorizationEntry entry,
      ) async {
        callbackInvoked = true;

        // Encode single entry to base64 XDR
        final base64Xdr = entry.toBase64EncodedXdrString();

        // POST to remote signing server with bearer token authentication
        final httpClient = http.Client();
        try {
          final response = await httpClient.post(
            Uri.parse(remoteSigningUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $bearerToken',
            },
            body: json.encode({
              'authorization_entry': base64Xdr,
              'network_passphrase': 'Test SDF Network ; September 2015',
            }),
          );

          if (response.statusCode != 200) {
            throw Exception('Remote signing failed: ${response.body}');
          }

          final jsonData = json.decode(response.body) as Map<String, dynamic>;
          if (!jsonData.containsKey('authorization_entry')) {
            throw Exception('Invalid server response: ${response.body}');
          }

          // Decode response back to SorobanAuthorizationEntry
          return SorobanAuthorizationEntry.fromBase64EncodedXdr(
            jsonData['authorization_entry'] as String,
          );
        } finally {
          httpClient.close();
        }
      }

      final jwt = await webAuth.jwtToken(
        contractId,
        [signerKeyPair],
        clientDomain: clientDomain,
        clientDomainSigningCallback: signingCallback,
      );

      expect(jwt, isNotEmpty);
      expect(callbackInvoked, isTrue);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
