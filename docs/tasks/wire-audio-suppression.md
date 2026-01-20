# Wire audio suppression through capability layer

## Context
- Audio input suppression is currently routed directly from ChatAudioFeature to WhisperTranscriberClient.
- We want suppression to flow through the STT capability so the app does not bypass capability wiring.

## Goals
- [x] Route suppression toggles through the Whisper STT capability API.
- [x] Remove direct dependency from ChatAudioFeature on WhisperTranscriberClient for suppression.
- [x] Keep suppression behavior unchanged from the user's perspective.

## Notes
- Current behavior relies on a shared transcriber instance; update wiring accordingly.
