# TTS resource model cleanup

## Context
- `RoleSelection.resourceID` is meant to hold the canonical provider resource (model/voice), yet TTS stores the language code there and keeps the real voice identifier in `TTSParams.voiceID`.
- Validation (`SetupValidityFeature`, `SetupHealthTypes`) and the UI assume “language = resource”, so we persist two coupled values that can drift apart while runtime code (`AppleTtsCapability`) only cares about the voice ID.
- Providers outside Apple may ship “universal” voices that require an explicit language parameter, which the current schema cannot express cleanly.

## Target shape
1. **Voice as the resource**  
   - `RoleSelection.resourceID` must equal the stable voice ID emitted in `CapabilityInventoryItem.ttsVoice`.  
   - Update comments/docs/tests accordingly; runtime paths (synthesis requests, validity, health) read the voice straight from `resourceID`.
2. **Explicit language parameter**  
   - Extend `TTSParams` with `languageCode: String?` (default `nil`). Apple leaves it empty; multi-language providers persist the requested locale alongside rate/pitch/volume.
3. **Voice metadata**  
   - Enrich `TTSVoice` with `primaryLanguage` + `supportedLanguageCodes: [String]`. Apple voices expose a single language; “universal” voices enumerate every supported locale so the UI can derive filters without abusing `resourceID`.
4. **UI + reducers**  
   - `TTSSelectionFeature` keeps the language picker by deriving languages from `supportedLanguageCodes`. Selecting a language updates `params.languageCode`; selecting a voice writes the voice ID directly to `resourceID`.
   - `SetupValidityFeature` only requires a non-empty voice ID. If a provider needs language validation, read `params.languageCode` to ensure the chosen voice claims that locale. `SetupHealthTypes` mirrors the same logic.
5. **Runtime**  
   - Apple capability no longer synthesizes a fallback voice: `TtsSynthesisRequest.modelID` already carries the AVSpeech voice ID. Leave the existing `params.voiceID` backfill temporarily for compatibility.

## Migration plan
1. **Reducer bridge**
   - When `TTSSelectionFeature` loads a legacy snapshot (`resourceID` looks like `en` and `params.voiceID` is set), treat the voice ID as canonical, derive the language from the catalog, and flag the record for rewrite.
   - After the voice inventory arrives, call `applySelection` once to persist `resourceID = voiceID` and move the language into `params.languageCode` (or drop it for Apple).
2. **Validation compatibility**
   - `SetupValidityFeature` accepts both layouts during rollout (voice in params vs resource) so users do not fall into `.invalid` between builds. Once migrations complete, remove the fallback.
3. **Storage writes**
   - Update `runSelectVoice` / `runApplySelection` to write `resourceID: voiceID` and include `languageCode` in params only when a provider actually needs it. `runSelectLanguage` becomes UI-only unless the provider requires the param.
4. **Tests + docs**
   - Refresh TTS setup tests, validity tests, and documentation (`docs/architecture/new-setup.md`, `RoleSelection` comments) to reflect “voice-as-resource”.

## Open questions
- Which non-Apple providers should the first iteration model? Enumerate their voice metadata to validate the new schema.
- How do we expose “voices with arbitrary locales” in the UI without overwhelming the picker (e.g. free-form language entry vs curated list)?

