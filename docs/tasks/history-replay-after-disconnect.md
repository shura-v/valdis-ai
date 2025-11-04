# History Replay After Disconnect

## Текущее устройство синка
- `ChatConversationFeature` при входе в беседу сразу переводит `historyPhase` в `.syncing`, вызывает `history.syncConversation` и не даёт `flushBufferedMessages`, пока статус не станет `.success` (или `.skipped` для локальных провайдеров).
- Повторные триггеры (`HistorySessionObserver` на `.connected`, смена провайдера, принудительный reset) снова ставят фазу в `.syncing` и инициируют тот же запрос; если `HistoryClient` вернул `.skipped` из-за неготовой сессии, фаза остаётся «syncing», поэтому UI продолжает блокировать отправку буфера.
- `HistoryClient` дожидается готового history-соединения, загружает курсор из `HistorySyncStateClient`, стягивает новые durable сообщения и сразу же применяет их в локальное хранилище: upsert сообщений, обновление активности, сохранение курсора и ACK временных сообщений. Ни `conversation.items.create`, ни `response.create` он сейчас не шлёт.
- После `.success` UI переводит фазу в `.idle` и выполняет flush: для server-backed провайдеров `ServerBackedMessageFacet.submit` отправляет пару (`conversation.items.create`, `conversation.response.create`), для on-device — `LocalMessageFacet.ingest` + `startResponse`.
- При реконнекте history capability снова делается `history.syncConversation`, но если ответ пустой, дополнительных отправок на сервер не производится: temp сообщения остаются в store до обычного flush’а от UI.

## Пробелы
1. History слой не фиксирует собственное понятие «initial sync завершён» и полностью зависит от UI-фазы. Это затрудняет вынесение реплея в сервис/актор: сам `HistoryClient` не знает, можно ли безопасно отправлять сообщения без участия `ChatConversationFeature`.
2. Нет механизма, который на disconnect→reconnect инициирует переотправку `conversation.items.create` из истории. Temp storage только ACK’ается по durable ответам, но повторных пушей нет.
3. Нужно явно гарантировать, что history реплей не трогает `response.create`: новые ответы должны продолжать запускаться только Messaging слоем.
4. При сериях реконнектов важно подтвердить, что идемпотентность `conversation.items.create` (по `message_id`) достаточно защищает нас от дублей, либо предусмотреть дополнительную политику повторов/дебаунс.

## Задачи
- [x] Вынести управление состоянием синка (наличие сессии, статус после первичной гидратации, очередь на реплей) в `HistoryPipeline`/`HistoryClient`, оставив UI пассивным потребителем.
- [x] Зафиксировать критерий «initial sync завершён»: `HistoryClient` теперь пишет флаг в `HistorySyncState` после первого успешного `history.sync`, читает его при выдаче состояния и сбрасывает при `resetState`/смене провайдера.
- [x] На событиях disconnect/reconnect history capability запускать переотправку `conversation.items.create` только для бесед с установленным флагом; `response.create` и temp сообщения не затрагивать.
- [x] Добавить условие: после истории и ACK темпов запускать `response.create` только если последнее актуальное сообщение в беседе принадлежит пользователю.
- [x] Добавить/обновить тесты `HistoryClient`/`HistoryPipeline`: реконнект без initial sync, реконнект после успешного sync, проверка отсутствия `response.create`.
- [x] Обновить документацию (`docs/new.md`, migration) описанием разделения «initial sync → replay only» и ссылкой на этот контракт.
- [ ] Добавить UI-индикацию history sync/replay: мини progress view в карточке беседы и в сайдбаре, поверх текущего `conversation.state`.

## Открытые вопросы
- Нужен ли лимит или бэкофф на количество подряд идущих реплеев, или достаточно серверной идемпотентности?
  Ответ: не нужен — один пользователь, сервер локальный (идемпотентность достаточна).
- Нужно ли сообщать UI о режиме «history replay» (бейдж, статус), или можно оставить это чисто серверной операцией?
