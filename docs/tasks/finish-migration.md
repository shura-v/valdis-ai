# Завершение миграции на сессионный стек v2

> **Scope**: закрываем задачи до и включая пункт 5 из раздела «Полный переход на v2»
> в `docs/inference.md`. Дополнительные доработки (Phase 6 и далее) описываются
> отдельно и сюда не входят.

## 1. Нативные HTTP-капакабилити
- Вынести код из `LLMProvider`-реализаций (`OllamaProvider`, `OpenAIProvider`,
  при наличии других HTTP-провайдеров — аналогично) в отдельные типы,
  реализующие `LlmCapability` без промежуточного адаптера.
- Аналогично вынести код из `SttProvider`/`TtsProvider` в `SttCapability`
  и `TtsCapability`, восстановив паритет фич и обработку ошибок.
- Прямо публиковать `LlmSessionEvent` и управлять порядком событий (`responseCreated`
  → `token`* → `responseCompleted`/`responseFailed`/`responseCancelled`).
- Сохранить совместимость конфигурации: идентификаторы моделей, политики ретраев,
  обработку отмен и ошибок должны повторять поведение провайдерского слоя v1.

## 2. Переключение фабрики
- Обновить `LlmCapabilityFactory.liveValue`, чтобы для HTTP-дескрипторов
  возвращались новые реализации вместо `legacyBridged`.
- Убедиться, что `SessionRegistry` и тесты используют только новые капакабилити,
  а fallback к `LegacyLlmCapabilityAdapter` больше не происходит.

## 3. Удаление адаптера ✅
- `LegacyLlmCapabilityAdapter` удалён вместе с путями создания и вспомогательными
  структурами — фабрика теперь возвращает только нативные capability.【F:Valdis/Core/v2/Capabilities/LlmCapabilityFactory.swift†L1-L88】
- Тесты переписаны на нативные реализации: HTTP-ветка использует
  `OllamaLlmCapability`, а интеграция чата замещена тестовой capability, чтобы
  подтверждать события без легаси-моста.【F:ValdisTests/v2/OllamaLlmCapabilityTests.swift†L1-L376】【F:ValdisTests/v2/Chat/ChatConversationFeatureTests.swift†L820-L1112】

## 4. Очистка workflow-клиента
- Привести `ChatWorkflowClient` и связанные зависимости к единому пути v2,
  убрать ветки и телеметрию, поддерживавшие провайдеры v1.
- Обновить интеграционные тесты (`Root`, `ChatConversation`, `Workflow`), чтобы
  они ожидали исключительно v2-последовательность событий и не создавали
  провайдеров через старую фабрику.

## 5. Демонтаж провайдерских интерфейсов v1
- Удалить протокол `LLMProvider`, его реализации (`OllamaProvider`,
  `ServerBackedProvider`, `OpenAIProvider` и т. д.), а также сопутствующие DTO,
  кодеки и вспомогательные фабрики.
- Снести `SttProvider` и `TtsProvider` вместе с их протоколами, кодеками и точками
  интеграции, оставив только capability-слой.
- Очистить DI-контейнеры, bootstrap и документацию от ссылок на провайдерский слой v1.
- Зафиксировать в тестах отсутствие зависимостей от `LLMProvider`, включая проверку
  компоновки (`Package.swift`) и целей Xcode.
- `WorkflowSessionsClient` пересобран поверх `LlmCapabilityFactory`/`SttCapabilityFactory`/`TtsCapabilityFactory`:
  он создаёт временные `LlmSession`/`SttSession`/`TtsSession` акторы, дожидается событий
  (`providerModelListResponse`, `SttSessionEvent.modelSupportResponse`, `TtsSessionEvent.voiceListResponse`)
  и завершает их без обращения к переходному `SessionFactory`. Real-time маршруты тоже
  используют клиента вместо старых провайдеров.【F:Valdis/Core/Dependencies/WorkflowSessionsClient.swift†L1-L250】【F:Valdis/Core/Infrastructure/Networking/Realtime/RealtimeRoutes.swift†L1-L220】

## Контрольный список приёмки
- [x] Ни одна ветка `LlmCapabilityFactory` не возвращает переходный мост.
- [x] `SessionRegistry` обслуживает только нативные капакабилити.
- [x] Интеграционные тесты `ChatWorkflow`/`Root` проходят без `LLMProvider`.
- [x] Билд не содержит ссылок на `LegacyLlmCapabilityAdapter`, `LLMProvider`,
      `SttProvider` и `TtsProvider`.
- [x] Документация обновлена: `docs/inference.md` и roadmap указывают на завершённую миграцию.


## Documentation

- Синхронизировать `doc/tasks/v2-phase*.md` и `docs/session-migration-plan.md`
- Обновить `docs/architechture.md`
