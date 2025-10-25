1) Executive summary

Go-with-risks — canonical boot sequence `attach → hydrate → flush → subscribe` соблюдается частично: очередь подтверждает `attach → hydrate → flush`, а история — `attach → hydrate → stream`, покрывая гидратацию, дедупликацию курсоров, промоушен темпов и дисциплину `CancelID.history` при повторном подключении.【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L9-L189】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L38-L417】【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L281】【F:ValdisTests/TempStoragePromotionTests.swift†L37-L244】 Проекции истории остаются стабильными при повторном подключении на зафиксированных данных.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L783-L1036】 SelectionBootstrapper автоматически проставляет history-mode с loopback-guard'ом, прежний риск снят.【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L142】【F:ValdisTests/SelectionBootstrapperTests.swift†L1-L94】 Однако в корневом стеке отсутствует шаг `reconcile(up)` между `hydrate` и `flush`: монитор выборов лишь инициирует перезагрузку (`.list(.reload)`/`.conversation(.requestHistory)`), а интеграционный тест фиксирует последовательность без `reconcile`, поэтому двусторонний синк ещё не реализован и должен появиться в начале Phase 5.【F:Valdis/Core/Runtime/SelectionChangeMonitor.swift†L35-L143】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L60-L121】 Дополнительно остаётся запланированный интеграционный тест, который свяжет `flush` с `subscribe` и подтвердит повторное использование `CancelID.history`.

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
| Loopback guard (history) | SelectionBootstrapperTests.testBootstrapUsesServerBackedHistoryOnIOSForRemoteServer; testBootstrapFallsBackToLocalHistoryOnIOSLoopback【F:ValdisTests/SelectionBootstrapperTests.swift†L21-L66】 | Covered | — |
| Sendable discipline | Audit: ChatShellPrototype reducer cancels on reuse и не пропускает события после окончания; ServerBackedHistoryProvider — actor, `AsyncStream.bufferingOldest`, @Sendable фабрика событий【F:Valdis/Core/v2/ChatShell/ChatShellPrototype.swift†L48-L200】【F:Valdis/Core/v2/History/ServerBackedHistoryProvider.swift†L3-L140】 | Covered | — |

3) Найденные разрывы и фиксы

• ☑ Пункт: Loopback guard (history) → Фикс: SelectionBootstrapper вычисляет history-mode по провайдеру LLM и форсирует `.local` для loopback либо не-remote подключений; покрыто SelectionBootstrapperTests для веток `.serverBacked`/`.local`.【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L142】【F:ValdisTests/SelectionBootstrapperTests.swift†L21-L66】 → Ссылка на коммит/PR: (этот PR)
• ☑ Пункт: History bootstrap (SelectionBootstrapper.ensureHistorySelection) → Фикс: добавлены `Capability.history`, HistorySelectionParams в SelectionContext и публикация снапшота/провайдера, а бутстраппер теперь вызывает `ensureHistorySelection()` и сохраняет выбор в RoleSelection.【F:Valdis/Core/Domain/Types/Capability.swift†L9-L13】【F:Valdis/Core/Presentation/SelectionContext.swift†L1-L33】【F:Valdis/Core/Presentation/SelectionContextProvider.swift†L12-L120】【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L142】 → Ссылка на коммит/PR: (этот PR)
• ☐ Пункт: Root upstream reconcile → Что не так: перед подпиской отсутствует шаг `reconcile(up)`, монитор выборов только инициирует `reload` без подъёма локальных create/edit/delete, интеграционный тест подтверждает последовательность без `reconcile`. → Фикс/тест: реализовать reconcile перед flush, покрыть интеграционным тестом с проверкой очереди и CancelID.history. → Ссылка: pending.【F:Valdis/Core/Runtime/SelectionChangeMonitor.swift†L35-L143】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L60-L121】

4) Риски для Фазы 5 и митигации

• Риск: отсутствует шаг `reconcile(up)` между `hydrate` и `flush`, локальные изменения не поднимаются до подписки. → План: реализовать reconcile и покрыть интеграционным тестом, привязать к тому же раннему milestone. → Срок: Фаза 5, неделя 1 (блокер для выхода). → Ответственный: команда Root/History.【F:Valdis/Core/Runtime/SelectionChangeMonitor.swift†L35-L143】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L60-L121】
• Риск: интеграционный тест, связывающий `flush → subscribe` и повторное использование `CancelID.history`, ещё не реализован. → План: написать при старте Phase 5. → Срок: Фаза 5, неделя 1. → Ответственный: команда Root/History.
• Снят: риск loopback guard для history. Митигация: SelectionBootstrapper принудительно ставит `.local` на macOS и проверяет loopback на iOS, что покрыто тестами `SelectionBootstrapperTests`.

5) Готовность по подпроектам Фазы 5

• Selection: history-mode автопроставляется с loopback-guard'ом, Snapshot публикует `history`, сценарии выбора history подтверждены тестами; интеграционный тест flush→subscribe остаётся в плане.【F:Valdis/Core/Presentation/SelectionContextProvider.swift†L12-L120】【F:Valdis/Runtime/SelectionBootstrapper.swift†L11-L142】【F:ValdisTests/SelectionBootstrapperTests.swift†L1-L66】
• Root: тесты подтверждают `attach → hydrate → flush → subscribe`, но отсутствует реализованный `reconcile(up)` между `hydrate` и `flush`; монитор лишь инициирует reload, интеграционный тест также не покрывает reconcile, поэтому двусторонний синк — открытый пункт Phase 5.【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L9-L189】【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L9-L417】【F:Valdis/Core/Runtime/SelectionChangeMonitor.swift†L35-L143】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L60-L121】
• List: проекции истории отсортированы и детерминированы при промоушенах и повторных attach.【F:ValdisTests/v2/ChatShellPrototypeTests.swift†L498-L1036】
• Conversation: cancel/stream/promote проверены на серверных событиях и дедупликации.【F:ValdisTests/v2/History/ServerBackedHistoryProviderTests.swift†L147-L400】

6) Решение

• Итог: Go-with-risks
• Блокеры (если есть): отсутствие `reconcile(up)` между `hydrate` и `flush` (двусторонний синк не реализован).
