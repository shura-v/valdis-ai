# Setup Ephemeral Probe Sessions

- [ ] Design `SetupSessionsClient` API for ephemeral capability sessions, keeping it layer-local (no legacy `SessionsClient`).
- [ ] Implement transient session creation that validates LLM/STT/TTS configuration without mutating persistent storage.
- [ ] Update setup reducers to use the ephemeral probe before committing provider changes.
- [ ] Add regression tests covering failed probe rollback.
- [ ] Document the flow and link from Stage C migration checklist.
