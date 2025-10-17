# План: перенос `handleProviderResponseCreate` в `OllamaProvider`

## Цель
Перенести всю логику обработчика `handleProviderResponseCreate` из `RealtimeRoutes` в `OllamaProvider`, чтобы провайдер полностью управлял созданием/игнорированием сообщений и сменой состояний беседы. `RealtimeRoutes` после изменения должен только принимать событие, находить активный провайдер и делегировать ему выполнение.

## Исходные зависимости
- `handleProviderResponseCreate` использует `ConversationRepo`, `MessageRepo`, `InferenceContextStore`, `GraphRunner`, `UUIDGenerator`, `DateProvider` и методы отправки событий (`sendConversationMessageCreated`, `sendConversationMessageIgnored`, `sendConversationStateChanged`, `sendError`).
- Провайдер пока не принимает эти зависимости и не умеет рассылать события через `RealtimeEventEmitter`.

## Шаги
1. **Расширить инициализацию провайдера.**
   - Добавить в `OllamaProvider` хранение ссылок на перечисленные репозитории/сервисы.
   - Передавать `RealtimeEventEmitter` как обязательную зависимость: провайдер всегда получает готовый эмиттер и использует его для доставки событий. Эмиттер сам решает, нужна ли фактическая отправка (например, читает `isUsingLocalRealtimeServer` из `AppSettings`).

2. **Реализовать обработчик в провайдере.**
   - Создать метод, который принимает параметры события `provider.response.create` и выполняет текущие шаги `handleProviderResponseCreate`: проверку беседы, создание или игнорирование сообщений, обновление состояния на `streaming`, запись в `InferenceContextStore`, запуск `GraphRunner`.
   - Все вызовы рассылки (`sendConversationMessageIgnored` и прочие) заменить на использование переданного эмиттера, сохранив `await`-семантику.

3. **Обновить `RealtimeRoutes`.**
   - В обработчике события получить активный `OllamaProvider` и вызвать новый метод, передав эмиттер соединения.
   - Удалить/упростить старую реализацию `handleProviderResponseCreate`.

4. **Покрыть изменённую логику тестами.**
   - Проверить, что провайдер корректно обрабатывает оба сценария (`created` и `ignored`), а `RealtimeRoutes` только маршрутизирует событие.

## Примечания
- Достаточно обновить текущий интерфейс `LLMProvider`, расширив его новым методом. Создавать дополнительные прослойки не требуется.
- Миграции хранилищ и изменение протокола событий не нужны на этом этапе.
