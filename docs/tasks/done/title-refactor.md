# Title generation refactor

> Note: учёт in-flight генерации (map/set) живёт **только на сервере**. iOS в server-backed режиме не пытается держать локальный busy-статус и не показывает ошибки; позже добавим ws-событие/ошибку, а для локального режима достаточно текущего disable в меню.

## Цель
Упростить генерацию заголовков: убрать отдельный `ConversationTitleGenerator`/клиент из UI и запускать `.title` строго через фасеты, используя уже собранный `InferenceRequest`/history.

## План
- [x] **UI → фасеты.** В `ChatListFeature` и контекстном меню отказаться от `ConversationTitleGeneratorClient`: ручной триггер уходит в текущий фасет (`LocalMessageFacet` напрямую, `ServerBackedMessageFacet` отправляет команду по websocket).
- [x] **Единый хелпер в фасете.** В `LocalMessageFacet` завести приватный запускатель, который принимает готовый `InferenceRequest` + history и гоняет `.title` через существующий `InferenceRunner` (без новой сборки selection/session). Автозапуск после ответа (`finalizeCompletion`) и ручной вызов используют этот же путь.
- [x] **Server-backed маршрут.** Для удалённого клиента добавить команду `conversation.title.regenerate` (force) → `RealtimeRoutes` на Mac дергает локальный фасет с актуальным `InferenceRequest`/history.
- [x] **Чистка дублирования.** Удалить актор `ConversationTitleGenerator`/клиент из DI и тесты на iOS, оставить тесты на новый путь через фасеты (локальный и server-backed).

## Позже
- Добавить ws-ошибку/событие о повторной генерации для server-backed и UI alert на iOS; локальный путь по-прежнему полагается на disable пункта меню. **Готово:** server-backed теперь шлёт `conversation.title.regenerate.failed` для `in_flight`/`skipped`, UI показывает автоскрывающийся баннер ошибки.
