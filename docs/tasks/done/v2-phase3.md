# Phase 3 reflection — parallel session stack

## Phase 3 — Параллельный стек сессий (Резюме и как это работает)

### Кратко для команды
- Реестр сессий живёт в отдельном акторе `CapabilitySessionStateRegistry`: он шарит экземпляры по ключу `(capability, providerID, baseURL, connectionType)`, ведёт ref-count, делает типобезопасный downcast и вызывает teardown, когда последний подписчик ушёл. Тесты проверяют хеши `SessionKey`, совместное создание, освобождение после ошибок и переиспользование `CancelID`.
  【F:Valdis/Core/v2/Sessions/CapabilitySessionStateRegistry.swift†L4-L197】【F:ValdisTests/v2/CapabilitySessionStateRegistryTests.swift†L6-L204】
- Capability-протоколы для LLM/STT/TTS описывают «чистые» команды и события без легаси DTO. Роутер модели (`ModelProvisioningRouter`) разводит стореджи (`download/ensure/pull`), а фабрики capability возвращают адаптеры или кидают `.unsupportedCombination`/`.capabilityUnavailable`. Это покрыто юнит-тестами маршрутизации и логирования.
  【F:Valdis/Core/v2/Capabilities/LlmCapability.swift†L3-L50】【F:Valdis/Core/v2/Capabilities/ModelProvisioning.swift†L3-L19】【F:Valdis/Core/v2/Capabilities/ModelProvisioningRouter.swift†L4-L43】【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L3-L40】【F:ValdisTests/v2/Capabilities/ModelProvisioningRouterTests.swift†L5-L127】
- Акторы `LlmSession`/`SttSession`/`TtsSession` принимают фабрику capability и `SessionPolicy`, транслируют события через `AsyncStream` с буфером, и на серверных провайдерах держат `ConversationOperationQueue` с дисциплиной `attach → hydrate → flush`. Покрытие доказывает, что события передаются один раз, ошибки завершают поток, очередь идемпотентна и логирует выработку.
  【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L4-L200】【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L4-L146】【F:ValdisTests/v2/LlmSessionTests.swift†L5-L87】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】

### Как всё стыкуется
1. `CapabilitySessionStateRegistry` находится в `DependencyValues` и переиспользует сессии для любых capability, так что повторные подписки идут через один живой канал и корректно освобождают ресурсы после `release` или исключения.
   【F:Valdis/Core/v2/Sessions/CapabilitySessionStateRegistry.swift†L85-L183】【F:Valdis/Core/v2/Dependencies/LlmSessionDependencies.swift†L4-L58】【F:ValdisTests/v2/CapabilitySessionStateRegistryTests.swift†L47-L205】
2. `LlmCapabilityFactory.liveValue` возвращает нативные реализации: HTTP-дескрипторы `ollama` попадают в `OllamaLlmCapability`, а серверные — в `ServerBackedLlmCapability`. Тесты подтверждают, что ветки поднимают нужные транспорты и выдают ожидаемую последовательность событий без fallback к легаси.
   【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】【F:ValdisTests/v2/OllamaLlmCapabilityTests.swift†L1-L376】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L820-L1112】
3. `ProviderSnapshot.conversationAuthority` сообщает, кто хранит историю; LLM-сессия смотрит на это поле, чтобы решить, подключать ли очередь операций. Очередь выстраивает команды, повторяет их до подтверждения и логирует warn при исчерпании попыток.
  【F:Valdis/Core/Domain/Models/ProviderInstance.swift†L118-L176】【F:Valdis/Core/v2/Conversations/ConversationAuthority.swift†L3-L41】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L35-L108】【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L30-L133】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L179】
4. Транспортные интерфейсы (`TransportConnection`, `WebSocketConnection`, `RestConnection`, `LocalExecutor`) дают единый контракт для команд, событий и provisioning-стрима. Фабрика транспортов сопоставляет `StorageKind × ConnectionType`, а тесты проверяют, что неподдерживаемые пары бросают `.unsupportedCombination` и логируются.
   【F:Valdis/Core/v2/Transports/TransportConnection.swift†L3-L24】【F:Valdis/Core/v2/Transports/TransportFactory.swift†L3-L97】【F:ValdisTests/v2/Transports/TransportFactoryTests.swift†L5-L170】
5. Вся связка живёт в `SessionPolicy`: общие лимиты буфера, ретраи и таймауты прокидываются и в capability, и в транспорт. Благодаря этому `AsyncStream` в сессиях ведёт себя одинаково на веб-сокете, REST и локальных исполнителях.
   【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L24-L127】【F:Valdis/Core/v2/Capabilities/ServerBackedLlmCapability.swift†L1-L200】【F:Valdis/Core/v2/Transports/TransportConnection.swift†L3-L16】【F:Valdis/Core/v2/Transports/TransportFactory.swift†L3-L97】

### Что получили
- Сессии стали модульными: любой capability или транспорт можно заменить, не затрагивая редьюсеры — они видят только потоки `LlmSessionEvent` и командные методы.
  【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L66-L127】【F:ValdisTests/v2/LlmSessionTests.swift†L5-L87】
- Серверная дисциплина разговоров выдержана: очередь гарантирует идемпотентность, порядок `attach → hydrate → flush`, и предупреждает, если ретраи исчерпаны.
  【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L30-L133】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】
- Все альтернативные провайдеры (Ollama, Apple, Whisper) помечены как local-authority, поэтому команды идут напрямую без очереди, а `NoopConversationsFacet` тихо отбрасывает серверные вызовы.
  【F:Valdis/Core/Domain/Models/ProviderInstance.swift†L118-L176】【F:Valdis/Core/v2/Conversations/Facets/LlmConversationsFacet.swift†L4-L68】【F:ValdisTests/v2/ProviderSnapshotConversationAuthorityTests.swift†L5-L26】

### Чек-лист готовности
- [x] Мини-префлайт: `SessionKey` — отдельный тип с тестами хешей/равенства; `ProviderError.unsupportedCombination` логируется через роутер/фабрики; потоки завершаются одной `.error` с буфером `droppingOldest` и уважают отмену `CancelID`.
  【F:Valdis/Core/v2/Sessions/CapabilitySessionStateRegistry.swift†L4-L197】【F:ValdisTests/v2/CapabilitySessionStateRegistryTests.swift†L6-L204】【F:Valdis/Core/v2/Capabilities/ModelProvisioningRouter.swift†L4-L43】【F:ValdisTests/v2/Capabilities/ModelProvisioningRouterTests.swift†L45-L73】【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L110-L171】【F:ValdisTests/v2/LlmSessionTests.swift†L5-L56】
- [x] Реестр сессий: actor реализован, использует `SessionKey`, ведёт ref-count и teardown, юнит-тесты покрывают совместное создание, освобождение и ошибки типов.
  【F:Valdis/Core/v2/Sessions/CapabilitySessionStateRegistry.swift†L38-L197】【F:ValdisTests/v2/CapabilitySessionStateRegistryTests.swift†L47-L169】
- [x] Capability-протоколы и фасеты: определены `LlmCapability`/`SttCapability`/`TtsCapability`, `ModelProvisioning`, `LlmConversationsFacet`; роутер хранит `StorageKind`-специфику и бросает `.unsupportedCombination`, что проверяется тестами.
  【F:Valdis/Core/v2/Capabilities/LlmCapability.swift†L3-L50】【F:Valdis/Core/v2/Capabilities/SttCapability.swift†L3-L35】【F:Valdis/Core/v2/Capabilities/TtsCapability.swift†L3-L34】【F:Valdis/Core/v2/Capabilities/ModelProvisioning.swift†L3-L19】【F:Valdis/Core/v2/Conversations/Facets/LlmConversationsFacet.swift†L4-L68】【F:Valdis/Core/v2/Capabilities/ModelProvisioningRouter.swift†L4-L43】【F:ValdisTests/v2/Capabilities/ModelProvisioningRouterTests.swift†L5-L73】
- [x] Сессионные акторы: LLM/STT/TTS принимают фабрики, транслируют команды, соблюдают буфер `droppingOldest`, завершают поток одной ошибкой и поддерживают teardown.
  【F:Valdis/Core/v2/Sessions/Llm/LlmSession.swift†L24-L200】【F:Valdis/Core/v2/Sessions/Stt/SttSession.swift†L9-L144】【F:Valdis/Core/v2/Sessions/Tts/TtsSession.swift†L9-L142】【F:ValdisTests/v2/LlmSessionTests.swift†L5-L87】【F:ValdisTests/v2/SttSessionTests.swift†L5-L54】【F:ValdisTests/v2/TtsSessionTests.swift†L5-L60】
- [x] Conversation authority и очередь: снапшот провайдера возвращает правильный authority, очередь проматывает `ConversationOp` в одной транзакции, тесты подтверждают порядок `attach → hydrate → flush`, идемпотентность и warn при истощении ретраев.
  【F:Valdis/Core/Domain/Models/ProviderInstance.swift†L118-L176】【F:Valdis/Core/v2/Conversations/ConversationAuthority.swift†L3-L41】【F:Valdis/Core/v2/Conversations/ConversationOperationQueue.swift†L30-L133】【F:ValdisTests/v2/ConversationAuthorityTests.swift†L4-L13】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】
- [x] Транспорты и provisioning: протоколы `TransportConnection` и фабрика покрывают все ветки, provisioning-стримы единообразны; тесты ловят unsupported-комбинации.
  【F:Valdis/Core/v2/Transports/TransportConnection.swift†L3-L24】【F:Valdis/Core/v2/Transports/TransportFactory.swift†L3-L97】【F:ValdisTests/v2/Transports/TransportFactoryTests.swift†L5-L170】
- [x] Capability и DI: зависимости регистрируют реестр, фабрики capability и `SessionPolicy`; фабрика выдаёт нативные реализации, а тесты проверяют HTTP и серверные сценарии.
  【F:Valdis/Core/v2/Dependencies/LlmSessionDependencies.swift†L1-L58】【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】【F:ValdisTests/v2/OllamaLlmCapabilityTests.swift†L1-L376】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L820-L1112】
- [x] Acceptance: проект собирается с новыми зависимостями, а тесты охватывают ref-count, CancelID reuse, очередь разговоров, завершение стрима и provisioning-маршруты.
  【F:Valdis/Core/v2/Dependencies/LlmSessionDependencies.swift†L4-L58】【F:ValdisTests/v2/CapabilitySessionStateRegistryTests.swift†L47-L205】【F:ValdisTests/v2/LlmSessionServerBackedQueueTests.swift†L5-L180】【F:ValdisTests/v2/LlmSessionTests.swift†L5-L87】【F:ValdisTests/v2/Transports/TransportFactoryTests.swift†L5-L170】【F:ValdisTests/v2/Capabilities/ModelProvisioningRouterTests.swift†L5-L73】

### Что остаётся за кадром
- UI ещё не переключён на новый стек: редьюсеры используют легаси клиентов, пока не закроем миграцию событий и историю.
- STT/TTS транспорты остаются заглушками — capability определены, но реальные адаптеры появятся в следующих фазах.
- Продакшн-фича-флаги по-прежнему держат v2-сессии выключенными; подключать их будем по мере замены UI и валидации History sync.

Всегда соотносимся с `docs/done/session-migration-plan.md`, чтобы новые изменения не расходились с целевой архитектурой фазы 3.
