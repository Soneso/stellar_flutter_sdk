# Stellar Flutter SDK Documentation

Welcome to the documentation for the Stellar SDK for Flutter. Whether you're building a wallet, integrating with anchors, or deploying smart contracts, you'll find what you need here.

## Documentation Structure

### Getting Started
- **[Quick Start Guide](quick-start.md)** - Your first transaction in 15 minutes
- **[Getting Started Guide](getting-started.md)** - Installation, keys, and account basics

### Core Usage
- **[SDK Usage](sdk-usage.md)** - Transactions, operations, queries, and common patterns
- **[Soroban Guide](soroban.md)** - Smart contract interaction

### Smart Accounts
- **[Smart Accounts Overview](smart-accounts/README.md)** - OpenZeppelin smart account support (passkeys, multi-signer, policies, context rules)
- **[Developer Onboarding](smart-accounts/onboarding.md)** - Concepts: signers, context rules, policies, deployer, relayer, verifier, indexer
- **[Trust and Deployment](smart-accounts/trust-and-deployment.md)** - Production setup: what a connect checks, account builds and upgrades, deployers, mainnet relayers
- **[API Reference](smart-accounts/api-reference.md)** - Every public symbol under `lib/src/smartaccount/`
- **[WebAuthn on iOS](smart-accounts/webauthn-ios.md)** - Associated Domains + AASA setup for iOS targets
- **[WebAuthn on Android](smart-accounts/webauthn-android.md)** - Digital Asset Links setup for Android targets
- **[WebAuthn on Web](smart-accounts/webauthn-web.md)** - RP ID, HTTPS, Permissions-Policy, CSP setup for Web targets

### Standards
- **[SEP Implementations](sep/README.md)** - Stellar Ecosystem Proposal support

### Migration Guides
- **[Migrating to 3.15.0](migration/3.15.0.md)** - Observable changes from 3.14.0
- **[Migrating to 3.13.0](migration/3.13.0.md)** - Observable changes from 3.12.0
- **[Migrating to 3.12.0](migration/3.12.0.md)** - Observable changes from 3.11.0
- **[Migrating to 3.9.0](migration/3.9.0.md)** - Observable changes from 3.8.0
- **[Migrating to 3.8.0](migration/3.8.0.md)** - Observable changes from 3.7.0
- **[Migrating to 3.6.0](migration/3.6.0.md)** - Observable changes from 3.5.0

## Tested Examples

All code examples in this documentation are tested. Runnable test files can be found in [`test/docsTest/`](../test/docsTest/).

## Getting Help

- **[GitHub Issues](https://github.com/Soneso/stellar_flutter_sdk/issues)** - Bug reports and feature requests
- **[GitHub Discussions](https://github.com/Soneso/stellar_flutter_sdk/discussions)** - Questions and ideas
- **[Stellar Discord](https://discord.gg/stellardev)** - Community support
- **[API Reference](https://pub.dev/documentation/stellar_flutter_sdk/latest/)** - DartDoc documentation

## Additional Resources

- **[Stellar Documentation](https://developers.stellar.org/)** - Official Stellar docs
- **[Horizon API Reference](https://developers.stellar.org/docs/data/apis/horizon/)** - Horizon endpoints
- **[Soroban Documentation](https://developers.stellar.org/docs/build/smart-contracts/)** - Smart contract guides

---

**Navigation**: [Quick Start →](quick-start.md)
