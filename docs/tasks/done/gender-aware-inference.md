# Gender-aware inference prompt

## Context
- We want the assistant persona to align with the selected TTS voice gender.
- Source of truth is always TTS voice gender, even when playback is not used.
- For server-backed flows, iPhone and Mac can have different TTS selections, so gender must come from the client payload.
- Neutral/unknown voice should be treated as male.

## Scope
- Add a small, explicit gender hint contract for inference requests.
- Thread the hint through local + server-backed pipelines without fallback to host-side TTS state.
- Inject a compact system prompt line derived from the hint.

## Plan
- [x] Define a shared inference gender hint type (`female` / `male` / `unknown`) and map `unknown -> male` at prompt assembly.
- [x] Extend request DTOs used by chat submit/resume paths (`LocalMessageRequest`, `InferenceRequest`, `LlmInferenceRequest`, realtime response envelopes) with optional gender hint.
- [x] Resolve gender on client from selected TTS voice inventory and attach it to every chat inference request (text + voice modes).
- [x] Forward hint through server-backed transport (`ConversationItemsCreateEvent.ResponseEnvelope`, `ConversationResponseCreateEvent`) and parse it in `RealtimeRoutes`.
- [x] Pass the parsed hint into `LocalMessageFacet` on host and into `InferenceRunner`.
- [x] Update prompt assembly to append one deterministic system instruction based on resolved gender (`female` or `male`; `unknown` coerced to `male`).
- [x] Add targeted tests for local path, realtime path, and prompt assembly behavior.

## Out of scope
- No avatar animation changes.
- No voice auto-selection logic changes.
- No random gender behavior.
