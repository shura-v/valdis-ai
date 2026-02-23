# Loop-back guard via runtime id

Статус: активная задача.

## Scope and intent

- Убрать текущие UI/server setup блокировки, которые запрещают server-backed на Mac только по факту запущенного локального сервера.
- Перенести защиту loop-back в runtime handshake: клиент передаёт `runtime_id` в WS connect path, сервер сравнивает с локальным runtime id.
- Если `runtime_id` совпал (клиент == этот же рантайм), сервер отклоняет подключение контролируемой `AppError`.

## Invariants

- Никаких silent fallback.
- Ошибка loop-back должна быть явной и пользовательской (`AppError`), с отдельным стабильным кодом.
- Runtime id генерируется на старте приложения (process lifetime), не персистится в БД.
- Runtime id используется только для loop-back guard и диагностики соединения.

## Plan

### Phase 1 — Contract and environment

- [ ] Добавить `runtimeId` в `AppEnvironment` (генерация на старте процесса, `Sendable`-безопасно).
- [ ] Зафиксировать формат поля в realtime connect/handshake contract (`runtime_id`).
- [ ] Добавить/обновить event модели и codec для передачи `runtime_id` в WS connect path.

### Phase 2 — Server-side guard

- [ ] В серверном обработчике WS handshake сравнивать входящий `runtime_id` с локальным `AppEnvironment.runtimeId`.
- [ ] При совпадении возвращать/эмитить контролируемую `AppError` (новый точечный nested code для loop-back reject).
- [ ] Добавить структурные логи для reject-сценария (`clientRuntimeId`, `serverRuntimeId`, reason=`loopback`).

### Phase 3 — Client behavior

- [ ] Прокинуть `runtime_id` во все server-backed WS подключения.
- [ ] Отобразить loop-back reject как штатную ошибку подключения в UI (без автоподмены режима).
- [ ] Убедиться, что reconnect не зацикливается бесконечно на loop-back reject.

### Phase 4 — Remove legacy guardrails

- [ ] Удалить текущие запреты/конфликт-предупреждения, завязанные только на “локальный сервер включён” в setup/UI.
- [ ] Удалить дублирующий guard в server settings/runtime validation (если остается только старый heuristic).
- [ ] Оставить единственный источник истины loop-back блокировки: runtime-id проверка в handshake.

### Phase 5 — Tests

- [ ] Unit: codec/model coverage для `runtime_id`.
- [ ] Integration: same-runtime connect -> deterministic loop-back `AppError`.
- [ ] Integration: different-runtime connect -> успешный connect.
- [ ] Regression: отсутствие старых heuristic-блокировок в setup/UI.

## Acceptance

- Server-backed можно включить на Mac даже при локальном сервере; блокировка происходит только при реальном self-connect.
- Same-runtime WS connect стабильно отклоняется с новым `AppError` кодом.
- Cross-device (`iPhone -> Mac`) подключение работает без ложных блокировок.
- В коде нет старых loop-back guard heuristic как источника бизнес-решения.
