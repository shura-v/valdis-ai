# Architecture Overview

This file stays intentionally small. Each subsystem has its own note inside `docs/architecture/`; skim this page first, then jump to the topic you need.

## Topic Map

- [`sessions.md`](architecture/sessions.md) – capability session registry, leasing rules, phase/state transitions, and how reducers observe them.
- [`session-ownership.md`](architecture/session-ownership.md) – one-owner lifecycle pattern for TTS/STT/LLM refactors, including allowed feature logic, forbidden ownership leaks, and review red flags.
- Inference: [local and realtime paths (HTML)](architecture/inference-paths.html) · [editable diagram (JSON)](architecture/inference-paths.json) · [ownership and reconnect contract](architecture/inference.md).
- [`stateful-llm.md`](stateful-llm.md) – Apple stateful flow: summary init, overflow retry, and session reuse rules.
- [`history.md`](architecture/history.md) – durable/temp history, sync phases, and chat restart rules.
- [`setup.md`](architecture/setup.md) & [`setup-deep-dive.md`](architecture/setup-deep-dive.md) – provider onboarding, `SetupAggregator`, readiness snapshots, and how setup tabs/onboarding consume them.
- [`cancel-active.md`](architecture/cancel-active.md) – cancellation + resume semantics, including chat supersede rules.
- [`whisper.md`](architecture/whisper.md) – audio/STT pipeline, Whisper capability wiring, and auto-send invariants.
- [`glossary.md`](glossary.md) – shared terminology (server-backed vs host runtime, single-writer storage, realtime server naming).

These files replace the old monolithic “workflow” doc; keep them updated when behaviour changes.

## Non-Negotiable Invariants

- **Single writer** – `StorageClient` is the only code that mutates SwiftData repositories. Reducers gather edits and call the client so ordering stays serialized even with concurrent features.
- **Session-authored truth** – `CapabilitySessionsClient` (and `SessionState`) are the sole authority for provider connectivity. Never invent connection IDs or cache leases beyond the documented flows.
- **Client-first UX** – no redundant guardrails, caching, or dedupe beyond what the upstream contract requires (see `AGENTS.md`). New reducers should favor direct user feedback even if it means extra work on the local server.
- **Modern concurrency** – treat `-warn-concurrency` warnings as errors, never pass non-`Sendable` values across suspension, and keep actor state minimal.
- **Real-time lifecycle invariant** – after `disconnecting(A) → disconnected(A)` the session is destroyed before we start `connecting(B)`. Only one session per capability exists at a time; no `connectionId` appears in APIs.

## When to Update This Page

- Add a link whenever a new architectural area gets its own note.
- Trim explanations here if they grow longer than a short paragraph; richer detail belongs in the scoped files.
- Cross-reference the latest changelog entry when you move or rename a topic so future readers can follow the breadcrumbs.

For code-level conventions, dependency wiring, and testing guidance see `docs/codestyle.md`, `AGENTS.md`, and `docs/tests.md`.
