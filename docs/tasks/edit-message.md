# Редактирование сообщений (local + server-backed)

Goal: позволить пользователю редактировать свои сообщения локально и через websocket; при редактировании помечать все последующие сообщения как удаленные (`isDeleted = true`).

## Scope
- Добавить кнопку редактирования справа от `copyButton` для пользовательских сообщений.
- При входе в редактирование скрывать из списка редактируемое и все последующие сообщения (UI-only).
- Подставлять текст редактируемого сообщения в нижний input (там, где создается новое).
- Добавить кнопку отмены (крестик) рядом с submit; стиль как у стоп-кнопки.
- Локальное редактирование с последующей отправкой команды на сервер (server-backed).

## Sync risks
- Дублирующее скрытие: UI скрывает сообщения, а модель уже помечена `isDeleted`; важно не показывать их при повторной синхронизации.
- Гонки при стриме: новые сообщения, пришедшие во время редактирования, должны оставаться скрытыми до выхода из режима.
- Порядок применения: локальная правка и серверное подтверждение должны приводить к одному и тому же `isDeleted` набору.

## Checklist
- [x] Найти точку расширения для редактирования в локальном и server-backed клиентах/редьюсерах.
- [x] Добавить команду редактирования, пометку `isDeleted` для всех сообщений после выбранного.
- [x] UI: кнопка edit, скрытие списка, подстановка текста в input, кнопка отмены.
- [x] Обновить/добавить тесты по `docs/tests.md`.
- [x] Обновить `docs/CHANGELOG.md`.

## Findings / Subtask
- Подзадача: спроектировать edit-flow на местах `ChatConversationFeature` (action/state), `ChatConversationTCARenderer` (фильтрация списка при edit), `ChatMessageRowView` (editButton рядом с copy), `ChatComposerView` (кнопка отмены рядом с submit), плюс добавление server-backed edit команды и обработчика обновлений в `ServerBackedMessageFacet` + новый request/handler в `RealtimeRoutes`.

## Plan: move message ownership to InferenceRunner (except history sync)
Goal: сделать `InferenceRunner` владельцем всех durable-мутаций сообщений (создание user/assistant, edit + delete-later) во всех путях, кроме history sync.

## Checklist
- [ ] Зафиксировать границы: какие мутации остаются в history sync, какие уходят в `InferenceRunner`.
- [ ] Добавить API в `InferenceRunner` для: create user message(s), edit user message + delete-later, create assistant message.
- [ ] Перевести `LocalMessageFacet.ingest` на `InferenceRunner` для создания user сообщений.
- [ ] Перевести server-backed edit (`RealtimeRoutes`) на `InferenceRunner` вместо прямых записей в репозиторий.
- [ ] Удалить/пометить мертвые пути прямых записей в `MessageRepo`.
- [ ] Обновить/добавить тесты под новые точки мутации.
