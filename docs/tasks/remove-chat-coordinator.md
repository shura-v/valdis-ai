% Remove ChatCoordinator

# Remove ChatCoordinator / ChatClient

## Контекст
- После миграции весь inference, независимо от того, идёт ли он «локально» или через realtime сервер, проходит через `LocalMessageFacet` → `InferenceRunner` → capability.
- `ServerBackedMessageFacet` раньше строил `ConversationItemsCreateEvent` и передавал его в `ChatClient.submit`, а тот — через `ChatCoordinator` → `InferenceSessionsClient`. На сервере (macOS) `RealtimeRoutes` всё равно вызывают local фасет напрямую.
- UI показывает конфликт, когда включён локальный realtime сервер и выбран server-backed провайдер (`CapabilitySetupFeature.State.serverBackedConflictMessage`, `CapabilitySetupView.providerConflictMessage`). `RealtimeServerRunner.validateLocalModeConfiguration` запрещает запуск сервера при активном server-backed провайдере. Значит, loopback-guard удерживает нас от “самого себя”.

Итог: `ChatCoordinator` и `ChatClient` больше не несут уникальной функции. Нам нужно убрать их хвосты и дать `ServerBackedMessageFacet` напрямую говорить с `InferenceSessionsClient`/capability.

## Цели
1. Удалить `ChatCoordinator` актор и все его helper-файлы (`ChatCoordinator+Actions.swift`, `ChatCoordinator+Helpers.swift`), вместе с `ChatClient` dependency и тестами.
2. Переписать `ServerBackedMessageFacet.stage/submit/resume` так, чтобы они формировали `LlmInferenceRequest` сами (используя `capabilitySessions`/`inferenceSessions`) и больше не звали `chatClient`.
3. Чётко задокументировать, что UI → server-backed путь: `ChatConversationFeature` → `ServerBackedMessageFacet` → realtime сервер → `LocalMessageFacet` (на маке). Локальный путь остаётся `ChatConversationFeature` → `LocalMessageFacet` напрямую.

## План

### 1. Подготовка/Loopback guard
- Подтвердить наличие предупреждений в UI (включён локальный сервер + server-backed provider) и validate guard при запуске сервера (`CapabilitySetupFeature.State.serverBackedConflictMessage`, `CapabilitySetupView.providerConflictMessage`, `RealtimeServerRunner.validateLocalModeConfiguration`). ✅ (см. docs/CHANGELOG.md entry).

### 2. `ServerBackedMessageFacet` → прямой inference
- `stage`: вместо `chatClient.setConversationContext` держим сессию сами (у фасета уже есть `capabilitySessions/inferenceSessions`). Контекст нужен только для того, чтобы знать `SessionState` → можно вызвать `capabilitySessions.current(.llm)` + проверить provider id.
- `submit`: directly build `LlmInferenceRequest` from `request.items` + history (если нужно подтянуть history — через `messageRepo`) и вызвать `inferenceSessions.runInference`.
  - Убедиться, что мы по-прежнему оборачиваем задачу в `Task<LlmResponseResult, Error>` для наблюдения (logic в `ServerBackedMessageFacet+InferenceObservation.swift`).
- `resumeResponse`: аналогично, формируем `LlmResponseResumeRequest` и звоним `inferenceSessions.resumeInference`.
- Cancel/active-response bookkeeping удаляется, потому что теперь всё управляется через `LocalMessageFacet` (и `ServerBackedMessageFacet` лишь ждёт события и обновляет temp/durable history).

### 3. Удаляем ChatCoordinator / ChatClient
- Удалить файлы:
  - `Valdis/Core/Dependencies/ChatClients/ChatCoordinator.swift`
  - `ChatCoordinator+Actions.swift`
  - `ChatCoordinator+Helpers.swift`
  - `ChatClient+Live.swift`
  - `ChatClient+Errors.swift`
  - Тесты, стабы, DI ключи.
- Обновить `Valdis/ValdisApp.swift` и `DependencyValues` — `ChatClient` больше не входит в граф.
- Удалить зависимости/инициализацию `chatClient` из `ServerBackedMessageFacet`, `ChatConversationFeature`, `RealtimeRoutesTests`, и т.д.

### 4. Очистка зависимостей/тестов
- Удалить `chatClient` из всех `DependencyValues`/`@Dependency` точек.
- Почистить `ChatConversationFeature` (теперь `flushEffect` не вызывает `chatClient.requiresConnection`/`chatClient.reset`, а просто полагается на `ServerBackedMessageFacet` и `capabilitySessions`).
- Обновить/удалить тесты: `ChatClientTests`, `ChatConversationFeatureTests` кейсы, проверявшие поведение координатора, должны быть адаптированы под новый поток (либо заменены на coverage server-backed фасета).

### 5. Документация
- Обновить `docs/architecture/inference.md` и `docs/tasks/prompts.md`/новый orchestrator-апдейт, добавив диаграмму: UI → Local/ServerBacked Facet → LocalMessageFacet (на mac)
- Удалить упоминания `ChatCoordinator` из `docs/codestyle.md`, `docs/tasks/done/migration.md`, чеклистов.

## Acceptance
- Сборка проходит, все зависимости `ChatClient`/`ChatCoordinator` удалены.
- Server-backed отправка сообщений через UI всё ещё работает: `ServerBackedMessageFacet` напрямую запускает inference (локальные/integ тесты зелёные).
- Realtime сервер (mac) продолжает использовать `LocalMessageFacet` для всех incoming events; Client и сервер больше не имеют “двойного” посредника.

## Notes
- Loopback guard (конфликт предупреждение + runner validation) остаётся ключевым: иначе можно было бы снова включить server-backed провайдера на машине, где уже запущен realtime сервер.
- При удалении следует внимательно обновить `ServerBackedMessageFacet` инференс-обсервер, чтобы cancel/retry логика сохранилась (раньше `ChatCoordinator` держал `activeResponses`; теперь это должен делать фасет через `observersByResponse`).
