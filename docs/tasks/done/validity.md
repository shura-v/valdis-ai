## Setup validity cleanup plan

1. **Normalize basic capability checks**
   - Keep the existing session-driven gating: if the capability is not connected yet, continue reporting `pending` / `sessionNotConnected`.
   - Once the session reports `.connected`, always validate the selected `resourceID` against the `sessionState.inventory` for *every* capability (LLM/STT/TTS). If the resource is missing from the inventory snapshot, report `invalid(.resourceMissing(...))`.

2. **Language-aware validation (STT / TTS)**
   - Read the current `AppSettings.languageCode` during validation; no background controllers.
   - STT: decode `STTParams` from the selection (or treat language as unspecified). If the selection’s language differs from AppSettings, report `invalid(.languageMismatch)` even if the model exists.
   - TTS: find the selected voice in the inventory; compare its base language with AppSettings. Mismatch → `invalid(.languageMismatch)`.

3. **Event triggers**
   - When AppSettings emits a new `languageCode`, simply trigger the regular `.refresh(.stt/.tts)` so the validation path above re-runs immediately.
   - When inventory or selections change (`capabilityEvents`), continue refreshing as we already do — the unified validation will now cover all cases.

4. **UI feedback**
   - Continue surfacing the capability status through `SetupTabsFeature` so the tab badges reflect new `languageMismatch` vs `resourceMissing` reasons without extra wiring.

This keeps validation self-contained, based on authoritative data (`SessionState.inventory`, `RoleSelection`, `AppSettings`), and removes ad-hoc mismatch flags.
