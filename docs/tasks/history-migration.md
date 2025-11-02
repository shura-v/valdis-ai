# History Capability Migration

## Context
- SelectionChangeMonitor currently glues LLM selection changes to history sync resets, coupling UI state with session lifecycle.
- Adding a dedicated history capability and session pipeline will let the setup/root layers consume History `SessionState` directly, removing bespoke monitors.
- This work precedes the remaining selection/session migration tasks to stabilise the architecture baseline.

## Goals
- Introduce `Capability.history` and extend `CapabilitySessionSelection`/registry wiring so history selection flows alongside llm/stt/tts.
- Provide `HistorySession` abstractions: server-backed sessions reuse the active LLM connection; other modes expose `NoopHistorySession`.
- Publish history `SessionState` through `CapabilitySessionStateRegistry` and `CapabilitySessionsClient`.
- Re-home history sync orchestration inside the root/history features, driven purely by history session events and before-disconnect hooks.
- Remove `SelectionChangeMonitor` and any Selection-layer knowledge of history teardowns.

## Tasks
1. **Capability surface**
   - [x] Extend `Capability` enum with `.history` and update all `allCases`/switch statements.
   - [x] Augment `CapabilitySessionSelection`, `SelectionLifecycle.applyCapabilitySelection`, and storage/bootstrap flows to carry an optional history provider snapshot.
2. **Session registry + factories**
   - [x] Add `HistoryCapabilityFactory` and corresponding session entry to `CapabilitySessionRegistry` (mirroring llm/stt/tts handling).
   - [x] For server-backed LLM selection, derive the history snapshot/connection from the LLM provider; otherwise feed a synthetic local snapshot that maps to `NoopHistorySession`.
   - [x] Ensure controlled disconnects for history emit before-disconnect hooks and share connection identifiers with the LLM session when reused.
3. **Session state exposure**
   - [x] Update `CapabilitySessionStateRegistry` default states and observers to include `.history`.
   - [x] Extend `CapabilitySessionsClient` with accessors for the history capability (current/observe/withSession/addHook/removeHook).
4. **Feature rewiring**
   - [x] Move history reset logic into the history/root reducers by subscribing to `sessions.observe(.history)` and registering per-connection hooks.
   - [x] Replace direct calls to `SelectionChangeMonitor` with reducer-driven effects; delete the monitor implementation and tests once parity is confirmed.
   - [x] History reducers do **NOT** read selection anymore — they consume only history `SessionState`.
   - [x] Rework history bootstrap so session selection occurs via the new capability pipeline instead of manual sync triggers.
5. **History pipeline extraction**
   - [ ] Развернуть `HistoryPipeline` (актор/сервис), который подписывается на `CapabilitySessionsClient.observe(.history)`, управляет before-disconnect hook'ами и генерирует эффекты (`list.reload`, `conversation.requestHistory`) без участия UI.
   - [ ] Перенести историю из `ChatRootFeature` и selection-слоя в этот актор; удалить оставшиеся зависимости от SwiftUI lifecycle и прямого хранения `SessionState` в UI.
   - [ ] Обновить unit/feature-тесты на новый pipeline интерфейс.
6. **Validation**
   - [ ] Добавить интеграцию, покрывающую server-backed swap, reconnect, локальный/noop режимы уже через `HistoryPipeline`.
   - [ ] Документировать обновлённый поток (`docs/architecture.md`, `docs/CHANGELOG.md`).

## Coordination with Selection Migration
- `docs/tasks/migration.md` should reference this document as a prerequisite branch of Stage B3.
- While history migration is in progress, pause checklist items in migration Stage B3/B4 that depend on history resets.
- After closing this document’s TODOs, resume the main migration plan and remove the temporary guard.
