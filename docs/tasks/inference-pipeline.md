# Inference pipeline migration

## Goals
- Перевести весь inference-поток (локальный и server-backed) на работу с `ProviderSnapshot` и `SessionState`, исключив прямое конструирование `ProviderDescriptor` в фичах и сервисах.
- Использовать `CapabilitySessionsClient` как единую точку доступа к активным сессиям LLM, включая наблюдение за состоянием, запуск inference и регистрацию before-disconnect hook'ов.
- Удалить зависимость от `SessionState.revision` и любых связанных счётчиков в inference-слое.

## Target contract
### InferenceSessionsClient
Клиент строится поверх `CapabilitySessionsClient` и предоставляет:
- `current(_ capability: Capability) async -> SessionState?` — снапшот состояния.
- `observe(_ capability: Capability, replayCurrent: Bool) -> AsyncStream<SessionState>` — стрим фаз подключения.
- `withActiveSession(capability: Capability, connectionId: UUID?, _ body: (SessionLease<LlmSession>) async throws -> R) async rethrows -> R` — доступ к активной LLM-сессии вместе с зафиксированным `SessionState` и guard-токеном.
- `runInference(_ request: InferenceCommand) async throws` — универсальная точка для запуска ответа; реализует маршрутизацию в зависимости от authority (`local/server`).
- `cancelInference(conversationID: UUID, responseID: UUID?) async` — отменяет активный ответ, учитывая connectionId и before-disconnect контекст.
- `events(capability: Capability) -> AsyncStream<LlmSessionEvent>` — подписка на события активной сессии без прямого использования Legacy registry.
- `addBeforeDisconnectHook(_ capability: Capability, connectionId: UUID?, handler: @escaping () async -> Void) async -> DisconnectHookToken?` и `removeBeforeDisconnectHook(_ token: DisconnectHookToken) async` — прокси к state registry.

### Session lifecycle expectations
- `SessionState` остаётся единственным источником данных о фазе/провайдере/ошибке; клиенты не кэшируют descriptor.
- Для локального режима `runInference` должен требовать фазу `connected` и наличие `conversationAuthority == .local`. При несоответствии возвращается целевой `SetupSessionsError.sessionUnavailable`.
- Before-disconnect hook'и регистрируются при запуске запроса и снимаются после события `responseCompleted/Failed/Cancelled`.
- Cancellation обязан очищать `InferenceContextStore` и запускать `CapabilitySessionsClient.clearDisconnectHooks` при принудительном сбое.

## ProviderDescriptor removal
- `ProviderDescriptor` последовательно удаляется из всех моделей и клиентов inference-слоя; вместо него прокидываем `ProviderSnapshot` или поля из `SessionState`/payload.
- `LegacySessionRegistry` и фабрики, которые ещё требуют descriptor, остаются неизменными, но новые вызовы к ним не добавляются. Старые entrypoints переписываем на `CapabilitySessionsClient`/`InferenceSessionsClient`.
- Для совместимости на время катки используем существующий флаг отката (`useLegacyInferencePipeline`) без введения дополнительных адаптеров.

## Rollout & validation plan
1. **Local-only (Phase D4)** — включаем новый клиент для `LocalMessageFacet` и `InferenceRunner`. Проверки: локальные интеграционные тесты (`LocalMessageFacetTests`), UX smoke для Ollama/Apple моделей, мониторинг ошибок inference.
2. **Server-backed (Phase D5)** — перевод `ChatClient` и `ServerBackedMessageFacet` на `InferenceSessionsClient`. Требуемые проверки: `ChatClientTests`, `ServerBackedMessageFacetTests`, e2e сценарий с удалённым провайдером, наблюдение за очередями и temp history.
3. **Realtime + UI (Phase D6)** — обновление `RealtimeRoutes`, `ChatConversationFeature`. Проверки: `RealtimeRoutesTests`, `ChatConversationFeatureTests`, manual QA для WS разрывов/повторных коннектов.
4. После каждой фазы — запись в changelog и проверка на ручных smoke-тестах; флаг отката `useLegacyInferencePipeline` остаётся доступным до финального Stage G.

## Open questions / follow-ups
- Нужен ли отдельный клиент для realtime probe/list или достаточно расширить `InferenceSessionsClient` вспомогательными методами (`probe`, `listModels`)?
- Требуется ли дополнительная защита от устаревших ответов после удаления `revision`, или достаточно текущего сторы и before-disconnect hook'ов?

## Next steps
1. Реализовать `InferenceSessionsClient` и адаптеры (Stage D3).
2. Перевести `LocalMessageFacet` и `InferenceRunner` на новый контракт, расширив `InferenceContextStore` (Stage D4).
3. Подготовить дизайн ревью перед включением server-backed и realtime фаз (Stage D5–D6).
