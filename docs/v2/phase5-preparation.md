1) Executive summary

Go-with-risks — тесты подтверждают, что флоу attach → hydrate → stream соблюдает дисциплины Phase 4/4b (гидратация, дедупликация курсоров, промоушен темпов и отмена CancelID) и что проекции остаются стабильными при повторном подключении.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L38-L417】【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L281】【F:ValdisTests/TempStoragePromotionTests.swift†L37-L244】 Основной риск перед Phase 5 — отсутствует loopback-guard для выбора истории, поэтому готовность отмечаем с риском.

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

4) Риски для Фазы 5 и митигации

• Риск: отсутствие loopback-guard может привести к попытке запускать history sync против локального провайдера при повторном attach. → План: добавить guard и тест при старте Phase 5. → Срок: Фаза 5, неделя 1. → Ответственный: команда Selection/History.

5) Готовность по подпроектам Фазы 5

• Selection: есть гэп — требуется loopback-guard и сценарии выбора истории.【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L124】
• Root: дисциплина attach → hydrate → stream подтверждена историями (`ChatShellPrototypeTests`), а очередь разговоров `LlmSession` выполняет attach → hydrate → flush перед выдачей операций.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L9-L104】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L1-L74】 Комбинированный сценарий `flush → subscribe` остаётся пробелом для Phase 5.
• List: проекции истории отсортированы и детерминированы при промоушенах и повторных attach.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L498-L1036】
• Conversation: cancel/stream/promote проверены на серверных событиях и дедупликации.【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L400】

6) Решение

• Итог: Go-with-risks
• Блокеры (если есть): loopback-guard для истории.
