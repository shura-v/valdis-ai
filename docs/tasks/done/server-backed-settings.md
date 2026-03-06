# Server-backed inference settings ownership

Статус: завершена.

## Контекст

- В `server-backed` режиме iPhone сейчас может управлять model selection и inference params, которые фактически используются на Mac-hosted runtime.
- Это размывает ownership конфигурации перед внедрением tools/MCP и будущего host-managed system prompt.
- Достаточно поменять UI policy и то, какие поля клиент отправляет в запросах; breaking changes в wire contract не нужны, совместимое расширение допустимо.

## Цель

- Сделать ownership inference settings в `server-backed` режиме явным и управляемым.
- Добавить на iPhone тумблер `Use Mac inference settings`.
- По умолчанию считать Mac источником истины для model selection и inference params.
- Не ломать wire contract и не удалять существующую поддержку client overrides.

## Scope and intent

- [x] Добавить отдельный user-facing toggle `Use Mac inference settings`.
- [x] Показывать toggle только для `server-backed` провайдера.
- [x] Показывать toggle только при активном server-backed подключении.
- [x] Трактовать toggle как верхнеуровневую policy ownership, а не как частный `LLMParams` switch.
- [x] Не включать в эту задачу MCP settings, tool architecture или server-side tool execution.

## Behavior

### Toggle ON (default)

- [x] Значение по умолчанию: `on`.
- [x] При `on` iPhone не показывает controls для model selection.
- [x] При `on` iPhone не показывает controls для inference params.
- [x] При `on` server-backed inference requests не отправляют `LLMParams`.
- [x] При `on` server-backed flow использует model/config, выбранные на Mac-hosted runtime.

### Toggle OFF

- [x] При `off` iPhone показывает controls для model selection.
- [x] При `off` iPhone показывает controls для inference params.
- [x] При `off` client behavior остаётся совместимым с текущими server-backed overrides.
- [x] При `off` server-backed inference requests продолжают отправлять `LLMParams`, как и раньше.

## UI placement

- [x] Разместить toggle в секции inference settings, но не маркировать его как чисто `params`-настройку.
- [x] Визуально отделить toggle от конкретных controls модели и params, чтобы было понятно: это policy ownership уровнем выше.
- [x] Не показывать toggle для local/in-device providers.
- [x] При отсутствии server-backed подключения toggle и связанные controls остаются скрыты, как и сейчас.

## State and persistence

- [x] Определить, где хранится флаг `Use Mac inference settings` для server-backed режима.
- [x] Значение должно иметь явный default `true`.
- [x] Не вводить сложную синхронизацию с Mac: это локальная client-side policy отправки overrides.
- [x] Не менять существующий wire contract ради этого флага.

## Request policy

- [x] На границе сборки server-backed inference request явно ветвить поведение по toggle.
- [x] При `Use Mac inference settings = true` не отправлять `LLMParams`.
- [x] Явно определить поведение для model selection overrides в том же policy слое, чтобы модель не осталась вне общего ownership rules.
- [x] Не добавлять fallback logic или смешанный режим "часть параметров с iPhone, часть с Mac" без отдельной задачи.

## Tests

- [ ] Unit: toggle hidden for non-server-backed providers.
- [ ] Unit: toggle hidden when server-backed session disconnected.
- [ ] Unit/UI: toggle visible when provider is server-backed and connection active.
- [x] Unit: toggle default is `on`.
- [x] Integration: when toggle is `on`, server-backed request omits `LLMParams`.
- [x] Integration: when toggle is `off`, server-backed request keeps current override behavior.
- [ ] Regression: model selection controls hide/show together with params controls according to ownership policy.

Примечание: по решению владельца задачи оставшиеся UI-policy тесты сознательно отложены; поведение подтверждено manual QA.

## Invariants

- Контракт запросов остаётся совместимым.
- `Use Mac inference settings` управляет ownership inference configuration, а не только `LLMParams`.
- В режиме `on` iPhone не навязывает Mac-hosted runtime ни модель, ни params.
- MCP/tools configuration не входит в scope этой задачи.
- Никаких silent fallback или скрытого смешивания ownership.

## Acceptance

- Для активного `server-backed` подключения на iPhone появляется toggle `Use Mac inference settings`.
- По умолчанию toggle включён.
- При включённом toggle iPhone скрывает model selection и inference params controls и не отправляет `LLMParams`.
- При выключенном toggle сохраняется текущее override-поведение клиента.
- Для non-server-backed режимов и для disconnected server-backed состояния toggle не показывается.
