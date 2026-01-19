# AppError migration

## Контекст
- Сейчас ошибки разрознены: `SessionFailure`, `CapabilityError`, `RealtimeErrorPayload`, и прямые `localizedDescription` в UI.
- Нужно централизовать user-facing тексты и коды, не ломая текущий UX.
- Уже заведены `Core/Errors` и `AppError` для realtime websocket цепочки.

## Цель
- Постепенно перевести весь UI и ключевые флоу на `AppError`.
- Убрать строковые эвристики и хранить стабильные коды.

## План миграции (поэтапно)

### Этап 1: Базовая инфраструктура (готово частично)
- [x] Ввести `Core/Errors/` с `AppError`, `AppErrorCode`, `AppErrorContext`, `AppErrorDetails`.
- [x] Подключить websocket ошибки: `ServerBackedWebSocketConnection` → `SessionFailure` → UI.
- [ ] Добавить адаптер `AppError.from(_ capabilityError: CapabilityError, context: AppErrorContext?)`.

### Этап 2: UI точки, где видит пользователь
- [ ] Настройки провайдера (setup): заменить прямые `error.message`/`localizedDescription` на `AppError`.
- [ ] Экран чата: ошибки соединения и отправки → `AppError`.
- [ ] Setup health/aggregator: использовать `AppError.summary/recovery`.

### Этап 3: Протоколы и доменные ошибки
- [ ] Заменить `CapabilityError` как transport для UI (оставив его внутри capability).
- [ ] Протянуть `AppError` в `SessionFailure`/`RealtimeSessionFailure` там, где это уместно.
- [ ] Убрать строковые эвристики везде, где они остались.

### Этап 4: Коды и тексты
- [ ] Поддерживать список кодов коротким, дробить по боли.
- [ ] Проверить ключевые ошибки: сеть, авторизация, misconfig, realtime handshake.

## Примечания
- Добавлять коды только по мере необходимости.
- Сохранять `underlying`/`debugDetails` для диагностики и логов.
