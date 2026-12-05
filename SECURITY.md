# Security Policy

## Supported Versions

Security fixes are provided for the latest release of Valdis on:

- macOS 15.6+ (App Store and direct GitHub releases)
- iOS / iPadOS 18.6+ (App Store)

## Reporting a Vulnerability

Do **not** open a public GitHub issue for security vulnerabilities.

Instead, report security issues privately by emailing **security@valdis.app** (or using GitHub's private vulnerability reporting if enabled on this repository).

Please include:

- A clear description of the vulnerability and its impact
- Steps to reproduce or a proof of concept
- Affected platform and app version (macOS or iOS/iPadOS)

You can expect an acknowledgement within 72 hours. Once confirmed, we will work on a fix and coordinate disclosure before publishing details.

## Security & Privacy Model

Valdis is a local-first application with zero telemetry (no analytics, crash reporting, or tracking). For full data-handling details, see the [Privacy Policy](https://valdis.app/privacy).

Key security boundaries to keep in mind:

- **Credentials & MCP auth:** OAuth tokens and custom headers for remote HTTP MCP servers are stored in the system Keychain.
- **Mac to iOS/iPadOS sync:** Sync runs peer-to-peer through the in-process Vapor REST and WebSocket server in the macOS app. Valdis does not operate cloud sync servers; you control network exposure (LAN or Tailscale is recommended).
- **External providers & Web Search:** Optional remote LLM endpoints (available in the direct macOS build) and optional Web Search send requests only to the services you explicitly configure.
- **Diagnostics & debug logs:** Optional debug logs exclude prompts, message content, context, tokens, and secrets.
