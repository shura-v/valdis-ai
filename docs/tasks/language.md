# Capability language selection plan

## Scope
Move language choice to the capability setup flow (LLM step) so STT/TTS share a single source of truth while keeping voice IDs as canonical TTS resources.

## Plan

1. **Data layer**
   - Extend `RoleSelection` with a `languageCode` field (empty string default) and thread it through `RoleSelectionRecord` / `RoleSelectionSnapshot`.
   - Ensure `RoleSelectionRepo` and `storageClient.selections.apply` persist and hydrate the new field alongside `resourceID` / `paramsJSON`.

2. **Global language selection (LLM setup)**
   - Implement the `languageSelection` block in `CapabilitySetupView` (shown for capability `.llm`): load supported languages via `AppleTTSVoiceCatalog.shared.load(forceRefresh: false)` using a dedicated effect, independent of capability sessions.
   - Present a picker bound to `RoleSelection.languageCode`; writes go through `CapabilitySetupFeature` → storage so the choice becomes the shared truth.

3. **Propagate language to other capabilities**
   - Update `CapabilityStore` / `CapabilitySelectionFeature` to expose `languageCode` in the STT/TTS states.
   - In `TTSSelectionFeature`, treat `selection.resourceID` strictly as the voice ID and read the default language from `selection.languageCode`. Language stays UI state for filtering; selecting a voice only updates `resourceID`. (If we allow changing language here, write back through the shared field.)
   - Mirror the same language consumption in STT so speech recognition picks the shared language unless explicitly overridden.

4. **Validation + docs**
   - Ensure setup validity / health logic reads the new field instead of inferring language from voice IDs.
   - Update `docs/CHANGELOG.md` after completing the task.
