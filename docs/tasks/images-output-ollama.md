# Ollama image output (assistant attachments)

Статус: активная задача.

## Scope and intent

- Добавить поддержку image output только для `Ollama` в текущем `POST /api/chat`.
- Поддержать attachments в сообщениях ассистента так же, как уже поддержаны у user-сообщений.
- Не менять контракты и поведение для других провайдеров (`OpenAI-compatible`, `Anthropic`, `Apple`, `ServerBacked`).
- Не использовать новые image endpoints и не переходить на Responses API в рамках этой задачи.
- Политика binary: сохраняем output-картинки `as is` (без перекодирования/нормализации в inference-path).

## Agreed incremental boundary

- Только `ProviderKind.ollama`.
- Только ответ `Ollama /api/chat`.
- Если провайдер вернул `message.images`:
  - сохраняем бинарь в `Attachment` storage;
  - привязываем `attachmentIDs` к assistant message;
  - UI отображает previews в assistant row.
- Если вместе есть `message.content`, сохраняем текст + картинки в одном assistant message.

## Out of scope (explicit)

- Любые изменения output-моделей для `OpenAI-compatible`/`Anthropic`.
- Миграция на `Responses API`.
- Изменение server-backed websocket контрактов.
- Любые fallback-эвристики “подставить/угадывать” бизнес-данные.

## Implementation plan (checklist)

### Phase 1 — Ollama capability output parsing + attachment persistence

- [ ] Расширить декодинг `Ollama /api/chat` response: поддержать чтение `message.images` наряду с `message.content`.
- [ ] Добавить в `OllamaLlmCapability` сохранение output-картинок как `AttachmentSnapshot` в локальное хранилище (`StorageAttachmentsClient`), без перекодирования (base64 -> bytes as is).
- [ ] Зафиксировать deterministic mapping `image -> attachmentID` и file-path под `Attachments/images`.
- [ ] Прокинуть `attachmentIDs` в assistant response payload capability-слоя.

### Phase 2 — LLM response event contract

- [ ] Минимально расширить event-builder путь, чтобы assistant `ConversationItemAddedEvent` мог нести `attachmentIDs`.
- [ ] Сохранить обратную совместимость: для провайдеров без image output `attachmentIDs` остаётся пустым.
- [ ] Обновить сбор результата (`LlmResponseResultCollector`) без изменения внешнего поведения completed/failed/cancelled.

### Phase 3 — Persistence + UI wiring for assistant attachments

- [ ] Исправить сохранение ассистентского сообщения в `InferenceRunner`: не терять `attachmentIDs` при `messageRepo.upsert`.
- [ ] Обновить `ChatMessageRowView`: показывать `AttachmentStripView` и для `assistant` сообщений (левое выравнивание, текущие размеры/preview pipeline).
- [ ] Убедиться, что `ChatConversationTCARenderer` корректно резолвит previews для assistant message attachments без отдельной ветки.

### Phase 4 — Tests

- [ ] Unit: `OllamaLlmCapabilityTests` — кейс `message.images` -> completed result с непустыми `attachmentIDs`.
- [ ] Unit: fallback-кейс text-only ответа сохраняет текущее поведение.
- [ ] Unit/Integration: `InferenceRunner` сохраняет assistant `attachmentIDs` в durable `MessageSnapshot`.
- [ ] UI-level/regression: assistant row рендерит preview strip для attachment IDs.

## Acceptance criteria

- Для Ollama output-картинок assistant message содержит валидные `attachmentIDs`, а соответствующие `Attachment` записи и файлы существуют в storage.
- Для Ollama text-only ответов поведение полностью прежнее.
- Для всех не-Ollama провайдеров поведение без изменений.
- Сборка зелёная, новые тесты покрывают parsing/persistence/UI path.
