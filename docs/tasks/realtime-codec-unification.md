# Realtime/ServerBacked Codec Unification

## Motivation
- Сократить время на синхронизацию двух контрактов (ServerBackedEvent ↔︎ RealtimeEvent).
- Избежать регулярных несовместимостей при добавлении новых realtime-типа или команд.
- Упростить тестовую инфраструктуру: один набор фикстур и кодеков для клиента и сервера.

## Target State
- Транспорт `ServerBackedWebSocketConnection` использует `RealtimeEventCodec` для сериализации/десериализации.
- Команды/ивенты в `ServerBackedLlmCapability`, `ServerBackedConversationsFacet` и сопр. клиентах строятся напрямую из `RealtimeEvent`-типов.
- Потоки сессий (`AsyncStream`) публикуют события в унифицированном виде `RealtimeSessionEvent`, а потребители (`LlmSession`, история, локальные executors) не зависят от транспорта.
- `ServerBackedCodec` больше не участвует в runtime-пути транспорта; остаточные вызовы (заглушки/тесты) переведены на `RealtimeEventEnvelope` и удалены.
- Слой `ServerBackedEvent`/`ServerBackedKind` снят; история и фасеты работают напрямую с `RealtimeEventEnvelope` и доменными структурами.
- Тестовые транспорты и заглушки используют те же энкоды/декоды, что и production-сервер.

### Зачем появился `RealtimeSessionEvent`
- Агрегировать состояние транспорта: `.connected`, `.disconnected` (с деталями повторной попытки) и `.failure` теперь приходят тем же потоком, что и полезная нагрузка (`RealtimeEventEnvelope`).
- Свести HTTP, WebSocket и локальные executors к общей подписи (`TransportConnection.events()`), чтобы политика повторных попыток/отмены работала одинаково.
- Избавиться от старого `ServerBackedSessionEvent`, который подтягивал server-only enum’ы и требовал двойного маппинга в сессиях и истории.
- Договориться о терминах: вместо «message» используем «envelope»/«payload», подчёркивая, что в потоке летит сериализованный `RealtimeEventEnvelope`.

## Migration Plan
1. **Подготовка типов**  
   - Использовать только типы, которые есть в RealtimeEvent. Если чего-то не хватает, дописать в этот файл. Важное уточнение: provider.response события покрываются conversation событиями. Сейчас рассинхрон.  

2. **WebSocket транспорт**  
   - Заменить использование `ServerBackedCodec` в `ServerBackedWebSocketConnection` на `RealtimeEventCodec` и `RealtimeEventEnvelope`.  
   - В логировании оставляем форматирование через `RealtimeEventEnvelope` (type + payload), добавляем fallback для не-UTF8.

3. **Команда → Event**  
   - `ServerBackedLlmCapability` и `ServerBackedConversationsFacet` отправляют команды, формируя `RealtimeEventEnvelope` через кодек.  
   - Удаляем собственные структуры вроде `ServerBackedProviderResponseCreateCommand`: используем `ConversationItemsCreateEvent` и т.д.

4. **Session/Event слой**  
   - Перевести фичи напрямую на `RealtimeEventEnvelope`, используя `RealtimeSessionEvent` как общий транспортный маркер.  
   - Проверить, что `LlmSessionEvent` продолжает получать все нужные данные.

5. **История и storage**  
   - `ServerBackedHistoryProvider`/фасеты читают realtime-события через `RealtimeEventEnvelope`, без промежуточных server-specific enum’ов.

6. **Тесты и заглушки**  
   - Обновить юнит/интеграционные тесты: фикстуры строятся через `RealtimeEventCodec` и `RealtimeEventEnvelope`.  
   - Удалить/адаптировать вспомогательные структуры, которые сериализовали payload вручную.

7. **Очистка**  
   - Удалить оставшиеся адаптеры `ServerBackedEvent`/`ServerBackedKind`, obsolete-типажи и вспомогательные конвертеры.  *(Готово: историю и фасеты питают `RealtimeEventEnvelope`, `ServerBackedJSON` заменён на `RealtimeJSON`, а вспомогательные `ServerBacked*` DTO удалены.)*
   - Обновить документацию по data-flow (Architecture / Server-backed).  *(Готово: разделы архитектуры теперь описывают поток `RealtimeSessionEvent` и деградацию `.unknown`.)*

## Risks & Mitigations
- **Синхронное обновление репо**: сервер и клиент должны выпускаться одной веткой → включаем автоматические тесты, которые гоняют round-trip реального кодека.  
- **Backward-совместимость**: не требуется, проект не в продакшене.  
- **Наблюдаемость**: логировать через ws.emit, если возможно (унификация логов). Дополнительные метаданные не сильно важны. В приоритете - голый поток событий в логах.

## Follow-up
- Настроить snapshot-тесты или golden-файлы для ключевых realtime-команд.  
- Проверить, что весь `docs/architecture` и on-boarding-инструкции апдейтнуты после удаления server-specific кодека.
