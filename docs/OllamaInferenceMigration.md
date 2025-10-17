# План: перенос `handleProviderResponseCreate` в `OllamaProvider`

## Цель
Перенести всю логику обработчика `handleProviderResponseCreate` из `RealtimeRoutes` в `OllamaProvider`, чтобы провайдер полностью управлял созданием/игнорированием сообщений и сменой состояний беседы. `RealtimeRoutes` после изменения должен только принимать событие, находить активный провайдер и делегировать ему выполнение.

## Исходные зависимости
- `handleProviderResponseCreate` использует `ConversationRepo`, `MessageRepo`, `InferenceContextStore`, `GraphRunner`, `UUIDGenerator`, `DateProvider` и методы отправки событий (`sendConversationMessageCreated`, `sendConversationMessageIgnored`, `sendConversationStateChanged`, `sendError`).
- Провайдер пока не принимает эти зависимости и не умеет рассылать события через `RealtimeEventEmitter`.

## Шаги
1. **Расширить инициализацию провайдера и маршрутизатора.**
   - Добавить в `OllamaProvider` хранение ссылок на перечисленные репозитории/сервисы, передавая **готовые экземпляры** через инициализатор. Никакие из этих зависимостей (включая `InferenceContextStore` и `GraphRunner`) не создаются внутри провайдера: они по-прежнему управляются внешним слоем и просто инжектируются.
   - Передавать `RealtimeEventEmitter` как обязательную зависимость и провайдеру, и `RealtimeRoutes`. Оба класса должны получать эмиттер через инициализатор и вызывать на нём методы отправки (`sendConversationMessageCreated`, `sendConversationMessageIgnored`, `sendConversationStateChanged`, `sendError`). Эмиттер сам решает, нужна ли фактическая отправка (например, читает `isUsingLocalRealtimeServer` из `AppSettings`).

2. **Реализовать обработчик в провайдере.**
   - Создать метод, который принимает параметры события `provider.response.create` и выполняет текущие шаги `handleProviderResponseCreate`: проверку беседы, создание или игнорирование сообщений, обновление состояния на `streaming`, запись в `InferenceContextStore`, запуск `GraphRunner` (используя переданную извне зависимость, а не создавая новый экземпляр).
   - Вызовы рассылки (`sendConversationMessageIgnored`, `sendConversationMessageCreated`, `sendConversationStateChanged`, `sendError`) заменить на обращение к хранимому `RealtimeEventEmitter`, сохранив `await`-семантику. Дополнительные вспомогательные методы `RealtimeRoutes`, завязанные на `send*`, перенести в провайдер или адаптировать под новый контракт эмиттера.

3. **Обновить `RealtimeRoutes`.**
   - В обработчике события получить активный `OllamaProvider` и вызвать новый метод без прокидывания эмиттера в аргументах: провайдер уже содержит ссылку на `RealtimeEventEmitter`.
   - Удалить/упростить старую реализацию `handleProviderResponseCreate`, а также вспомогательные методы `send*`, которые больше не используются напрямую.

4. **Покрыть изменённую логику тестами.**
   - Проверить, что провайдер корректно обрабатывает оба сценария (`created` и `ignored`), а `RealtimeRoutes` только маршрутизирует событие.

## Примечания
- Достаточно обновить текущий интерфейс `LLMProvider`, расширив его новым методом. Создавать дополнительные прослойки не требуется.
- Миграции хранилищ и изменение протокола событий не нужны на этом этапе.
