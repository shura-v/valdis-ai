# Дорожка 2: локальный режим и локальный сервер

## Цели
- Утвердить `LocalMessageFacet` и локальный сервер как эталонный пайплайн для on-device инференса, включая проверку режимов и восстановление удалённых бесед. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
- Обеспечить единые гарантии durability для локальных сообщений и событий `conversation.*`/`message.*` вне зависимости от источника. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
- Синхронизировать UI, InferenceRunner и вспомогательные клиенты так, чтобы локальный режим можно было тестировать изолированно от server-backed инфраструктуры. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.

## Основные шаги
1. **Валидация выбора провайдера и режима**. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
   - При старте локального режима проверять, что активный `ProviderInstance.llm.kind` не равен `.serverBacked`; при нарушении возвращать конфигурационную ошибку и предлагать пользователю сменить провайдера до запуска инференса.
   - Синхронизировать проверку с локальным сервером: если сервер запущен, блокировать любые действия, которые потребуют server-backed транспорта, включая history sync и health-check.
2. **Durable запись сообщений и состояний**. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
   - Пользовательские и ассистентские сообщения записывать в `MessageRepo` до запуска инференса, соблюдая переданные `messageId` и `conversationId`.
   - При восстановлении удалённой беседы гарантировать сброс `isDeleted`, создание новой беседы при отсутствии записи и перевод состояния `Conversation.state` через `.streaming` → `.idle`/`.error` в зависимости от результата инференса.
3. **Единый экземпляр `LocalMessageFacet`**. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
   - Обеспечить, чтобы UI и все входящие источники событий (например, WebSocket) использовали один экземпляр фасета, исключая двойную обработку и дубли событий.
   - `InferenceRunner` запускать сразу после записи пользовательского сообщения, поддерживая on-device и HTTP транспорты без ожидания серверных подтверждений.
4. **Локальный сервер и рассылка событий**. См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
   - Локальный сервер должен публиковать только durable события `message.*` и `conversation.*`, синхронные с данными в хранилище.
   - В настройках сохранять возможность выбора серверных провайдеров, но блокировать фактическое использование в локальном режиме и сигнализировать о конфликте режимов через UI.

## Контрольные вопросы
- Локальный режим запускается без использования capability `.history` и без зависимостей от server-backed очередей? См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
- Успешно ли проходят тестовые сценарии восстановления удалённых бесед и повторного инференса? См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
- Конфликты между локальным сервером и провайдерами с `kind == .serverBacked` выявляются до запуска инференса? См. также docs/tasks/local-mode-server.md, docs/tasks/new-architecture-migration.md, docs/architecture/inference.md.
