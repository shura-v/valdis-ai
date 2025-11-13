## Connection IDs cleanup (server-backed sessions)

- **Goal**: stop threading `connectionId` through client-facing APIs. Every capability keeps a single active session; history/LLM/TTs/STT consumers should always talk to "the current" session instead of guessing IDs.
- **Reality**: disconnect workflow is already linear (`disconnecting → hooks → teardown → new session → connecting`), so hooks observe the same live session the rest of the app uses. Passing IDs around only risks picking a stale entry.

### Plan
1. **Registry API**
   - Drop the `connectionId` parameter from `sessionForLlm`, `withLlmSession`, `withLlmLease`, `withHistorySession`, etc.
   - Keep connection tracking internal for logging/teardown/disconnect hooks, but never expose IDs outside `CapabilitySessionRegistry`.
2. **Clients**
   - Update `CapabilitySessionsClient` (and the generated dependency) so `with…Session` helpers always use the active session; history just calls the LLM session path directly.
   - Remove `connectionIdFromContext`/`CapabilitySessionDisconnectContext` usage except where hooks require it.
3. **Callers**
   - Touch `HistoryClientActor`, `InferenceSessionsClient`, `ChatConversationFeature`, and any other code that previously forwarded IDs; they now just request the session.
4. **Tests**
   - Simplify stubs/mocks to stop simulating multiple IDs. Disconnect-hook tests should assert ordering using the existing hook tokens without relying on explicit IDs.
5. **Documentation**
   - Audit `docs/architecture/*.md` (sessions, realtime, history) to ensure they explicitly state the “single session per capability / shared websocket / no connectionId in API” rule and update diagrams or prose if they still describe the legacy pattern.

Once this is done, history syncing automatically shares the live LLM websocket (no extra wait/backoff logic), and server-backed chat resumes flushing as soon as the session reaches `.connected`.
