# Contributing to Valdis

Thank you for your interest in contributing to Valdis.

## Code & Asset Licenses

- Source code is licensed under the **GNU Affero General Public License v3.0** ([LICENSE](LICENSE)).
- Bundled 3D avatar assets and branding are licensed separately ([LICENSE-ASSETS.md](LICENSE-ASSETS.md)).
- Do not submit third-party assets (3D models, animations, textures, audio, or icons) unless their license explicitly permits redistribution under compatible open terms (e.g., CC0, MIT, or Apache-2.0) and you document the source and license.

## Contributor License Agreement (App Store Distribution)

Valdis is distributed on the Apple App Store and as notarized macOS builds. Because the Apple App Store Terms of Service conflict with pure AGPL-3.0 distribution for third-party code, a contributor grant is required to include external contributions in official releases.

By submitting a pull request, patch, or other contribution to this repository, you confirm that:

1. You have the legal right to submit the contribution.
2. You license your contribution under the **GNU AGPL v3.0** as stated in [LICENSE](LICENSE).
3. You additionally grant the project maintainer (**Alexander Vlasov**) a perpetual, worldwide, non-exclusive, royalty-free, irrevocable license to use, modify, sublicense, and distribute your contribution under alternative or proprietary distribution terms — including distribution via the Apple App Store, TestFlight, and notarized macOS releases.

You retain copyright over your own contributions.

## Development & Tests

- Requirements: Xcode with Swift 6 support, macOS 15+ / iOS 18+ SDKs.
- Follow the conventions in [AGENTS.md](AGENTS.md), [docs/codestyle.md](docs/codestyle.md), and [docs/tests.md](docs/tests.md).
- Run tests before opening a PR:
  ```bash
  make test
  ```
- Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages.
