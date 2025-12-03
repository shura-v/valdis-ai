## STT autosubmit guardrails

Voice dictation should never create unbounded RTTs or payloads. When a user is dictating via STT and they speak continuously for more than **60 seconds** without pausing, the capture session must automatically:

1. Finish the current transcription and submit it as a chat message immediately.
2. Restart listening right away so the user can keep talking, with their next words recorded as a brand‑new message without manual interaction.

This lives entirely in the STT client UI layer. No server or transport changes are required. The auto-submit loop ensures long dictations don’t exceed chunking limits while preserving a seamless “keep talking” experience.
