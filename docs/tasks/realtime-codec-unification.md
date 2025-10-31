# Realtime/ServerBacked Codec Unification

## Motivation
- Сократить время на синхронизацию двух контрактов (ServerBackedEvent ↔︎ RealtimeEvent).
- Избежать регулярных несовместимостей при добавлении новых realtime-типа или команд.
- Упростить тестовую инфраструктуру: один набор фикстур и кодеков для клиента и сервера.

## Target State
- Транспорт `ServerBackedWebSocketConnection` использует `RealtimeEventCodec` для сериализации/десериализации.
- Команды/ивенты в `ServerBackedLlmCapability`, `ServerBackedConversationsFacet` и сопр. клиентах строятся напрямую из `RealtimeEvent`-типов.
- `ServerBackedEvent`, `ServerBackedCodec` и `ServerBackedKind` устранены; клиент и сервер оперируют исключительно `RealtimeEvent`-типами.
- Тестовые транспорты и заглушки используют те же энкоды/декоды, что и production-сервер.

## Migration Plan
1. **Подготовка типов**  
   - Использовать только типы, которые есть в RealtimeEvent. Если чего-то не хватает, дописать в этот файл. Важное уточнение: provider.response события покрываются conversation событиями. Сейчас рассинхрон.  

2. **WebSocket транспорт**  
   - Заменить использование `ServerBackedCodec` в `ServerBackedWebSocketConnection` на `RealtimeEventCodec`.  
   - В логировании оставляем форматирование через `RealtimeEventEnvelope` (type + payload), добавляем fallback для не-UTF8.

3. **Команда → Event**  
   - `ServerBackedLlmCapability` и `ServerBackedConversationsFacet` отправляют команды, формируя `RealtimeEventEnvelope` через кодек.  
   - Удаляем собственные структуры вроде `ServerBackedProviderResponseCreateCommand`: используем `ConversationItemsCreateEvent` и т.д.

4. **Session/Event слой**  
   - Перевести фичи напрямую на `RealtimeEvent`.  
   - Проверить, что `LlmSessionEvent` продолжает получать все нужные данные.

5. **История и storage**  
   - `ServerBackedHistoryProvider`/фасеты читают realtime-события через общий маппер, без промежуточных server-specific enum’ов.

6. **Тесты и заглушки**  
   - Обновить юнит/интеграционные тесты: фикстуры строятся через `RealtimeEventCodec`.  
   - Удалить/адаптировать вспомогательные структуры, которые сериализовали payload вручную.

7. **Очистка**  
   - После перехода удалить `ServerBackedEvent`, `ServerBackedCodec`, `ServerBackedKind`, obsolete-типажи и вспомогательные конвертеры.  
   - Обновить документацию по data-flow (Architecture / Server-backed).

## Risks & Mitigations
- **Синхронное обновление репо**: сервер и клиент должны выпускаться одной веткой → включаем автоматические тесты, которые гоняют round-trip реального кодека.  
- **Backward-совместимость**: не требуется, проект не в продакшене.  
- **Наблюдаемость**: логировать через ws.emit, если возможно (унификация логов). Дополнительные метаданные не сильно важны. В приоритете - голый поток событий в логах.

## Follow-up
- Настроить snapshot-тесты или golden-файлы для ключевых realtime-команд.  
- Проверить, что весь `docs/architecture` и on-boarding-инструкции апдейтнуты после удаления server-specific кодека.
