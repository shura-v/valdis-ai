# Завершение миграции на сессионный стек v2

> **Status:** ✅ выполнено. План зафиксирован для истории — фазы temp-first epic продолжаются в [`docs/tasks/sync-and-inference.md`](../tasks/sync-and-inference.md).
> **Scope:** закрываем задачи до и включая пункт 5 из раздела «Полный переход на v2» в `docs/architecture/inference.md`. Дополнительные доработки (Phase 6 и далее) вынесены в отдельный эпик.

## 1. Нативные HTTP-капакабилити
- Вынести код из `LLMProvider`-реализаций (`OllamaProvider`, `OpenAIProvider`, при наличии других HTTP-провайдеров — аналогично) в отдельные типы, реализующие `LlmCapability` без промежуточного адаптера.
- Аналогично вынести код из `SttProvider`/`TtsProvider` в `SttCapability` и `TtsCapability`, восстановив паритет фич и обработку ошибок.
- Прямо публиковать `LlmSessionEvent` и управлять порядком событий (`responseCreated` → `token`* → `responseCompleted`/`responseFailed`/`responseCancelled`).
- Сохранить совместимость конфигурации: идентификаторы моделей, политики ретраев, обработку отмен и ошибок должны повторять поведение провайдерского слоя v1.

## 2. Переключение фабрики
- Обновить `LlmCapabilityFactory.liveValue`, чтобы для HTTP-дескрипторов возвращались новые реализации вместо `legacyBridged`.
- Убедиться, что `CapabilitySessionStateRegistry` и тесты используют только новые капакабилити, а fallback к `LegacyLlmCapabilityAdapter` больше не происходит.

## 3. Удаление адаптера ✅
- `LegacyLlmCapabilityAdapter` удалён вместе с путями создания и вспомогательными структурами — фабрика теперь возвращает только нативные capability.【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】
- Тесты переписаны на нативные реализации: HTTP-ветка использует `OllamaLlmCapability`, а интеграция чата замещена тестовой capability, чтобы подтверждать события без легаси-моста.【F:ValdisTests/v2/OllamaLlmCapabilityTests.swift†L1-L376】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L820-L1112】

## 4. Очистка workflow-клиента ✅
- `ChatClient.live` больше не обращается к провайдерам v1: координация выполняется через `CapabilitySessionStateRegistry` и `LlmCapabilityFactory`, создавая и освобождая только v2-сессии `LlmSession` по терминальным событиям.【F:Valdis/Core/Dependencies/ChatClient.swift†L55-L200】
- Интеграционные тесты `ChatConversationFeature`, `ChatShellPrototype` и `ChatClient` проверяют v2-последовательности событий и работают с capability-фабриками вместо старой провайдерской фабрики.【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L19-L146】【F:ValdisTests/v2/Root/RootFlushSubscribeIntegrationTests.swift†L10-L130】【F:ValdisTests/v2/Chat/ChatClientTests.swift†L5-L174】

## 5. Демонтаж провайдерских интерфейсов v1 ✅
- `SetupSessionsClient` создаёт временные `LlmSession`/`SttSession`/`TtsSession` акторы через capability-фабрики, ожидает `providerModelListResponse`, `SttSessionEvent.modelSupportResponse` и `TtsSessionEvent.voiceListResponse` и завершает их без переходного `SessionFactory` или `LLMProvider` слоёв; провижнинг STT также построен на capability API.【F:Valdis/Core/Dependencies/SetupSessionsClient.swift†L1-L203】
- Реал-тайм маршруты используют `CapabilitySessionsClient` для probe/list, а попытки вызвать удалённый мост отвечают ошибкой вместо делегации старым провайдерам.【F:Valdis/ServerRuntime/RealtimeRoutes.swift†L5-L760】
- DI-контейнер приложения собирает `CapabilitySessionsClient`, `InferenceSessionsClient` и `SetupSessionsClient` из capability-фабрик и прокидывает во все workflow/setup фичи, заменяя упоминания провайдерских клиентов v1.【F:Valdis/ValdisApp.swift†L120-L410】
- Архитектурная документация отражает завершение демонтажа мостов `LLMProvider` и `SessionFactory`, фиксируя фабрики и тесты как единственные источники истины.【F:docs/architecture.md†L63-L88】

## Контрольный список приёмки
- [x] Ни одна ветка `LlmCapabilityFactory` не возвращает переходный мост.
- [x] `CapabilitySessionStateRegistry` обслуживает только нативные капакабилити.
- [x] Интеграционные тесты `ChatClient`/`Root` проходят без `LLMProvider`.
- [x] Билд не содержит ссылок на `LegacyLlmCapabilityAdapter`, `LLMProvider`, `SttProvider` и `TtsProvider`.
- [x] Документация обновлена: `docs/architecture/inference.md` и roadmap указывают на завершённую миграцию.
