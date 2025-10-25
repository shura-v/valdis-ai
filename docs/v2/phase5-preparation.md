1) Executive summary

Go-with-risks — canonical boot sequence `attach → hydrate → flush → subscribe` соблюдается частично: очередь подтверждает `attach → hydrate → flush`, а история — `attach → hydrate → stream`, покрывая гидратацию, дедупликацию курсоров, промоушен темпов и дисциплину `CancelID.history` при повторном подключении.【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L9-L189】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L38-L417】【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L281】【F:ValdisTests/TempStoragePromotionTests.swift†L37-L244】 Проекции истории остаются стабильными при повторном подключении на зафиксированных данных.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L783-L1036】 Phase 5 добавит интеграционный тест, который свяжет `flush` с `subscribe` и проверит повторное использование `CancelID.history`, а пока основной риск — отсутствует loopback-guard для выбора истории, поэтому фиксируем готовность с риском.

2) Матрица «план → фактические тесты»

| План (docs/tasks/v2-phase4.md) | Тест(ы) | Статус | Действие |
| --- | --- | --- | --- |
| No pre-hydrate writes | ChatShellPrototypeTests.testHydrateCompletesBeforeStorageMutations【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L633-L695】 | Covered | — |
| Single terminal error → finish() | ChatShellPrototypeTests.testHistoryStreamFailureCompletesAndIgnoresSubsequentEvents【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L128-L193】 | Covered | — |
| CancelID reuse cancels | ChatShellPrototypeTests.testDetachCancelsHistoryStream; testReattachCancelsPreviousHistoryStream; testReattachSameConversationCancelsHistoryEffects【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L84-L126】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L421-L496】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L698-L780】 | Covered | — |
| Temps→promote ID-preserving | TempStoragePromotionTests (conversation/message happy-path + mismatch + cleanup); ServerBackedHistoryProviderTests.testMessageCreatedPromotesTempAndAdvancesCursor【F:ValdisTests/TempStoragePromotionTests.swift†L37-L244】【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L227】 | Covered | — |
| @Query merge stable | ChatShellPrototypeTests.testHydrateEventsAreOrderedByTimestamps; testHistoryProjectionSortsAndDeduplicatesHydrateEvents; testHistoryProjectionRemainsStableAcrossReattach【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L498-L630】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L783-L1036】 | Covered | — |
| Cursor advancement (server-only) | ChatShellPrototypeTests.testCursorPersistenceWaitsForRemoteConfirmation; testHydrateDropsDuplicateCursorEventsAndPersistsGreatestPair; ServerBackedHistoryProviderTests.testLexicographicOrderingAdvancesCursor【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L195-L340】【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L284-L400】 | Covered | — |
| Dedup by (updatedAt, id) | ChatShellPrototypeTests.testHydrateDropsDuplicateCursorEventsAndPersistsGreatestPair; testStreamDuplicateCursorEventsAreIgnored; testHistoryProjectionSortsAndDeduplicatesHydrateEvents【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L260-L418】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L783-L908】 | Covered | — |
| Loopback guard (history) | — | Missing | Добавить guard + тест в SelectionBootstrapper/Selection слой (см. п.3). |
| Sendable discipline | Audit: ChatShellPrototype reducer cancels on reuse и не пропускает события после окончания; ServerBackedHistoryProvider — actor, `AsyncStream.bufferingOldest`, @Sendable фабрика событий【F:Valdis/Core/v2/ChatShell/ChatShellPrototype.swift†L48-L200】【F:Valdis/Core/v2/History/ServerBackedHistoryProvider.swift†L3-L140】 | Covered | — |

3) Найденные разрывы и фиксы

• ☐ Пункт: Loopback guard (history) → Что не так: SelectionBootstrapper пока не устанавливает режим истории и не проверяет loopback URL, из-за чего серверный провайдер может остаться активным при локальном подключении.【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L124】 → Фикс/тест: реализовать guard `(providerKind == .serverBacked && connectionType == .remote && !isLoopback(baseURL))` и покрыть Selection-тестом. → Ссылка на коммит/PR: —
• ☐ Пункт: History bootstrap (SelectionBootstrapper.ensureHistorySelection) → Что не так: сторедж публикует только RoleSelection для LLM/STT/TTS и не содержит отдельного репозитория/снапшота для истории, поэтому SelectionContext тоже не имеет `history`-состояния, а бутстраппер заканчивает работу на `ensureTTSSelection()` без шага `ensureHistorySelection()`.【F:Valdis/Core/Composition/Storage.swift†L24-L107】【F:Valdis/Core/Presentation/SelectionContext.swift†L10-L25】【F:Valdis/Runtime/SelectionBootstrapper.swift†L19-L124】 → Фикс/тест: добавить персистентный history-selection (repo + снапшот + паблишер в SelectionContext), реализовать `ensureHistorySelection()` с guard из плана фазы и покрыть Selection-тестом, подтверждающим ветки `.serverBacked`/`.local`.【F:docs/tasks/v2-phase5.md†L14-L65】 → Ссылка на коммит/PR: —

4) Риски для Фазы 5 и митигации

• Риск: отсутствие loopback-guard может привести к попытке запускать history sync против локального провайдера при повторном attach. → План: добавить guard и тест при старте Phase 5. → Срок: Фаза 5, неделя 1. → Ответственный: команда Selection/History.

5) Готовность по подпроектам Фазы 5

• Selection: есть гэп — требуется loopback-guard и сценарии выбора истории.【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L124】
• Root: каноническая последовательность `attach → hydrate → flush → subscribe` разбита тестами — `LlmSessionServerBackedQueueTests` покрывает `attach → hydrate → flush`, а `ChatShellPrototypeTests` подтверждают `attach → hydrate → stream`; интеграционный тест, который свяжет `flush` с `subscribe`, запланирован на Phase 5.【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L9-L189】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L9-L417】
• List: проекции истории отсортированы и детерминированы при промоушенах и повторных attach.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L498-L1036】
• Conversation: cancel/stream/promote проверены на серверных событиях и дедупликации.【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L400】

6) Решение

• Итог: Go-with-risks
• Блокеры (если есть): loopback-guard для истории.
