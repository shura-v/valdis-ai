# Phase 6 — Bidirectional history reconcile

## Контекст
- Phase 5 закрепляет последовательность `attach → hydrate → flush → subscribe` и дисциплину `CancelID.history`, но локальные правки пока не поднимаются на сервер автоматически.
- Состояние истории хранится единым курсором на conversation; очереди `ConversationOperationQueue` уже умеют отправлять `create/edit/delete`, но не связаны с history boot-секвенцией в runtime.
- Реализация reconcile должна соблюсти гарантию "no pre-hydrate writes" и не нарушить текущий bootstrap Selection → Root → List → Conversation.

## Цель фазы
- Добавить шаг `reconcile(up)` в корневой бутстрап, чтобы каждый триггер выполнял `attach → hydrate → reconcile(up) → flush → subscribe` для списка разговоров и активного диалога.
- Поднять локальные записи (`localOnly`, `updatedAt` свежeе сервера, пометки `isDeleted`) в очередь до подписки, сохраняя идемпотентность по client-ID.
- Сохранить одноактивный history-стрим: повторные триггеры переиспользуют `CancelID.history`, завершая предыдущий поток ровно одним `finish()`.

## Что сделать
1. **Bridge Root ↔︎ Queue**
   - Расширить `SelectionChangeMonitor`/Root зависимости, чтобы после `hydrate` запускался расчёт диффа и постановка операций в `ConversationOperationQueue`.
   - Дождаться `flushDone` перед выдачей `.conversation(.subscribe)` и `.list(.reloadFinished)`.
2. **Diff & enqueue**
   - Вычислить различия между локальными и серверными данными (конверсации + сообщения) и сформировать батчи `create*/edit*/delete*` с client-ID.
   - Убедиться, что `WorkflowStorageClient` не получает записей до завершения `hydrate`.
3. **Error handling**
   - На ошибках очереди логировать warn, не запускать подписку и планировать повтор с экспоненциальной задержкой (можно переиспользовать текущие ретраи).
4. **Триггеры**
   - Подключить reconcile к тем же триггерам, что и существующий bootstrap (provider change, reconnect, foreground activation и т.д.).

## Acceptance
- [ ] Каждый триггер выполняет `attach → hydrate → reconcile(up) → flush → subscribe` (журнал событий подтверждает порядок).
- [ ] Локальные `create*` создают записи на сервере без дублей; `edit*` отправляются только для более свежих локальных версий; `delete*` (если включены) снимают записи и не появляются повторно.
- [ ] До завершения `hydrate` сторедж не мутируется (покрыто тестами).
- [ ] Подписка стартует только после успешного `flush`; ошибки очереди ведут к warn и отсутствию подписки.
- [ ] Не более одного активного history-стрима; повторные триггеры завершают старый `.finish()` и стартуют новый после flush.

## Тесты
- Интеграция Root: happy-path reconcile (create + edit), подтверждение порядка событий, курсор и проекции без дублей.
- Интеграция Root: задержанный `flush` блокирует `subscribe`, повторное подключение переиспользует `CancelID.history`.
- Интеграция Root: ошибка `flush` → warn, без подписки, последующий успех восстанавливает последовательность.
- Unit: diff-подсчёт отдаёт корректные батчи для create/edit/delete, идемпотентность по client-ID.
