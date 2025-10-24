# Phase 4 reflection — Storage alignment

## Guiding principles
- Preserve the single-writer rule by funnelling every optimistic history touch through `WorkflowStorageClient`, keeping temps and durable records separate but convergent on identifiers.【F:Valdis/Core/Dependencies/WorkflowStorageClients.swift†L61-L197】【F:docs/architecture.md†L369-L433】
- Match temp entities to their durable counterparts byte-for-byte so promotion never re-keys a conversation or message, sustaining deterministic reconciliation after reconnects.【F:Valdis/Core/Domain/Models/TempHistory.swift†L15-L197】【F:docs/architecture.md†L321-L335】
- Render UI directly from SwiftData via paired `@Query` sources that merge, deduplicate by ID, and sort by `(createdAt, id)` so projections remain stable while promotions run in-place.【F:docs/architecture.md†L397-L432】

## What landed
- `TempConversation` now ships beside `TempMessage`, shares the same identifier surface, and round-trips through snapshot helpers for transactional promotion.【F:Valdis/Core/Domain/Models/TempHistory.swift†L15-L197】
- `WorkflowStorageClient.tempHistory` exposes create/promote/delete helpers that wrap the underlying repositories and execute transactions on behalf of reducers, satisfying the single-call promotion contract.【F:Valdis/Core/Dependencies/WorkflowStorageClients.swift†L61-L197】
- Conversation and message repositories guard promotions with explicit identifier checks, execute durable upserts, and delete temps in the same SwiftData transaction.【F:Valdis/Core/Persistence/Repositories/ConversationRepo.swift†L66-L94】【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L72-L106】
- The production schema and storage composition register both temp entities so app launch wiring and DI expose the helpers without additional feature work.【F:Valdis/ValdisApp.swift†L57-L113】【F:Valdis/Core/Composition/Storage.swift†L35-L45】
- History sync wiring now understands `promoteConversation` / `promoteMessage` mutations, aligning hydration ordering with promotion-ready snapshots for downstream phases.【F:Valdis/Core/v2/History/HistorySyncModels.swift†L78-L112】

## Marching order (realised)
1. Ship temp model parity (`TempConversation` + snapshots) to unblock transactional promotion alongside existing message flow.【F:Valdis/Core/Domain/Models/TempHistory.swift†L15-L197】
2. Thread repository-backed helpers through `WorkflowStorageClient.tempHistory` so reducers gain atomic create/promote/delete entry points without touching SwiftData contexts directly.【F:Valdis/Core/Dependencies/WorkflowStorageClients.swift†L61-L197】
3. Assert promotion behaviour with focused tests that cover identifier preservation, mismatch failures, and temp cleanup for both entity types.【F:ValdisTests/TempStoragePromotionTests.swift†L37-L245】
4. Document the merge-and-render recipe in the architecture guide to keep UI code aligned with the transactional storage surface.【F:docs/architecture.md†L397-L432】

## Merge & promote flow
- Reducers call `createConversation` / `createMessage` on the temp client to persist optimistic state with client-generated IDs.【F:Valdis/Core/Dependencies/WorkflowStorageClients.swift†L176-L190】
- Server confirmations surface as durable snapshots that feed `promoteConversation` / `promoteMessage`, triggering a single SwiftData transaction that upserts the durable record, verifies the identifier, and deletes the temp row.【F:Valdis/Core/Persistence/Repositories/ConversationRepo.swift†L66-L94】【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L72-L106】
- Tests confirm the durable row keeps the original identifier and the temp table is empty post-promotion, demonstrating the full optimistic cycle.【F:ValdisTests/TempStoragePromotionTests.swift†L37-L140】

## Invariants (now contractually enforced)
- **Identifier preservation:** Promotion throws `TempPromotionError.identifierMismatch` if IDs diverge, and the happy path proves the durable model retains the original UUID.【F:Valdis/Core/Domain/Models/TempHistory.swift†L11-L13】【F:Valdis/Core/Persistence/Repositories/ConversationRepo.swift†L66-L94】【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L72-L106】【F:ValdisTests/TempStoragePromotionTests.swift†L37-L174】
- **Transactional promotion:** Durable upsert + temp deletion run within a single SwiftData transaction so queries never observe duplicate identifiers.【F:Valdis/Core/Persistence/Repositories/ConversationRepo.swift†L71-L93】【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L77-L105】
- **Temp cleanup:** Promotion paths leave temp tables empty for the promoted IDs, verified via fetch assertions in unit tests.【F:ValdisTests/TempStoragePromotionTests.swift†L37-L245】
- **UI merge discipline:** Views merge durable and temp queries, dedupe by ID, and sort by `(createdAt, id)` per documented guidance, preventing flicker during promotion.【F:docs/architecture.md†L397-L432】

## Verified coverage
- `TempStoragePromotionTests` exercise identifier preservation, mismatch error handling, and temp cleanup for both conversations and messages using the live storage client surface.【F:ValdisTests/TempStoragePromotionTests.swift†L37-L245】
- History sync models enumerate promotion mutations so hydration ordering respects durable IDs before Phase 4b hooks in remote cursors.【F:Valdis/Core/v2/History/HistorySyncModels.swift†L78-L112】

## Integration points
- `WorkflowStorageClient.live` binds the promotion helpers to the shared `Storage` container, ensuring TCA reducers keep a single dependency surface for both optimistic and durable writes.【F:Valdis/Core/Dependencies/WorkflowStorageClients.swift†L83-L198】【F:Valdis/Core/Composition/Storage.swift†L35-L45】
- Application bootstrap registers the temp models in the schema so promotions remain available in production builds and previews without conditional wiring.【F:Valdis/ValdisApp.swift†L57-L113】
- History sync ordering utilities consume promotion snapshots, bridging Phase 4 promotion guarantees into the upcoming sync pipeline.【F:Valdis/Core/v2/History/HistorySyncModels.swift†L78-L112】

## Go/No-Go gate — **Go**
- ✅ ID preservation verified for both entity types via `TempStoragePromotionTests.testPromoteConversationPreservesIdentifier` / `.testPromoteMessagePreservesIdentifier` with mismatch guard tests covering the failure path.【F:ValdisTests/TempStoragePromotionTests.swift†L37-L174】
- ✅ Transactional promotion observed in repository implementations; durable upserts and temp deletions occur in one `modelContext.transaction` block.【F:Valdis/Core/Persistence/Repositories/ConversationRepo.swift†L71-L93】【F:Valdis/Core/Persistence/Repositories/MessageRepo.swift†L77-L105】
- ✅ Architecture doc captures the `@Query` merge contract, ensuring UI consumers have a canonical rendering recipe aligned with the promotion behaviour.【F:docs/architecture.md†L397-L432】

## Follow-ups (Phase 4b — out of scope here)
- History provider cursor sync and hydration ordering by `(updatedAt, id)` for durable history reconciliation.
- Cursor persistence via `HistorySyncStateClient` and integration with reconnect pipeline.
- Extending merge logic to cover `(updatedAt, id)` lexicographic comparisons during server-driven history replay.
