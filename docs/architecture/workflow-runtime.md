# Workflow Runtime Overview

This document captures the architecture that now powers provider setup flows. It
explains how `WorkflowRuntime` turns strongly typed intents into persistence
side-effects, and how the TTS selection feature composes those intents to keep UI
state and cached selections in sync.

## Goals

- **Single orchestration surface**: All effectful work for setup screens is
  executed by `WorkflowRuntime`, which interprets `AppIntent` values and emits
  typed `RuntimeEvent`s for the UI layer. 【F:Valdis/Runtime/WorkflowRuntime.swift†L16-L60】
- **Separation of concerns**: TCA features update ephemeral UI state and only
  talk to the runtime. Persistence details (providers, repositories, caches)
  stay in the runtime and `AppDependencies`. 【F:Valdis/Features/Selection/TTS/TTSSelectionFeature.swift†L198-L287】【F:Valdis/Runtime/WorkflowRuntime.swift†L101-L194】
- **Cache coherence**: Persisting a selection always flows through
  `AppDependencies.applySelection` so `RoleSelectionRepo`, `LastInstanceRepo`,
  and `LastResourceRepo` remain aligned. 【F:Valdis/Runtime/WorkflowRuntime.swift†L145-L189】

## Intent mapping

1. `TTSSelectionFeature` constructs `AppIntent.tts` values when the user refreshes
   voices, changes languages, or applies a selection. 【F:Valdis/Features/Selection/TTS/TTSSelectionFeature.swift†L206-L287】
2. The runtime maps those intents into graph-level intents that determine the
   concrete handler to run. 【F:Valdis/Runtime/WorkflowRuntime.swift†L18-L60】
3. Handlers execute inside an `AsyncStream`, yielding `RuntimeEvent`s as work
   completes (listing voices, persisting a selection, reporting errors). 【F:Valdis/Runtime/WorkflowRuntime.swift†L62-L194】
4. The feature consumes the stream and reduces the events back into UI state so
   the view remains reactive. 【F:Valdis/Features/Selection/TTS/TTSSelectionFeature.swift†L237-L320】

## Ordering guarantees

Language coercion can trigger an automatic voice pick. To avoid racing the
persistence of the coerced voice with the language update, the feature
concatenates the language intent with a follow-up `.applySelection` effect. This
ensures the language write finishes before the voice is re-applied. 【F:Valdis/Features/Selection/TTS/TTSSelectionFeature.swift†L230-L262】

## Provider descriptors vs. provider kind

Listing voices requires the full provider descriptor (base URL, keychain
reference), while persisting selections only needs the provider kind. The TTS
intents now carry the minimal data each handler needs, keeping payloads small
while still enabling the runtime to resolve providers and update caches. 【F:Valdis/Runtime/Intents/AppIntent.swift†L13-L40】【F:Valdis/Runtime/WorkflowRuntime.swift†L101-L194】

## Next steps

Other capability setup flows (e.g. STT, vision) can adopt the same axis by:

1. Defining intent payloads alongside their TCA features.
2. Routing feature effects exclusively through `WorkflowRuntime`.
3. Reusing `AppDependencies.applySelection` (or similar façade helpers) so
   selection caches stay coherent across screens.

Start migrations by moving individual screens/features to TCA while keeping
`SelectionContext` as a temporary adapter. This lets new reducers hydrate and
subscribe through the runtime without forcing a big-bang replacement of every
`SelectionContext` dependency. Once a capability’s flows are fully on intents
and the runtime exposes the necessary selection accessors, replace the remaining
`SelectionContext` consumers with runtime-backed dependencies and finally retire
the context.

As additional screens migrate, extend the runtime with new capability-specific
intents and handlers while keeping shared persistence helpers centralized.

Always refer to docs/CodeStyle.md when refactoring.

