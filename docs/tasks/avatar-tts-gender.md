# Avatar TTS gender mapping

Goal: derive avatar gender from the selected TTS voice by storing a normalized gender on inventory voices.

## Scope
- Add a non-optional gender field to `TTSVoice` (default `.unknown`).
- Map provider-specific gender labels into the normalized gender when building TTS voice inventory.
- Use the selected `voiceID` to find the matching inventory voice and pass its gender into `AvatarView`.

## Checklist
- [ ] Add a `TTSVoiceGender` enum (or reuse an existing shared enum) with `.female/.male/.unknown`.
- [ ] Store normalized gender on `TTSVoice` and persist through inventory.
- [ ] Map Apple TTS voice metadata into the normalized gender; set `.unknown` when missing.
- [ ] Update selection/voice lookup to hand gender into `AvatarView` via the audio UI.
- [ ] Add/update tests covering gender mapping and voice lookup.
