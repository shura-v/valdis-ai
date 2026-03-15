# Tool Skip By Conversation

## Goal

Ввести единый `skip tools` flow для текущего inference, привязанный только к `conversation_id`.

Цель:
- пользователь не отменяет конкретную tool;
- пользователь может пропустить все tools в текущем inference;
- local и remote path ведут себя одинаково;
- уже запущенные tools быстро завершаются neutral/empty result, а не фатальной ошибкой;
- новые tool calls в рамках того же inference больше не стартуют.

## Why

Текущая модель вокруг `tool.execute.cancel` и `request_id` слишком низкоуровневая для продукта:
- пользователь мыслит не “отменить конкретный tool request”, а “пропустить tools и получить ответ быстрее”;
- owner жизненного цикла сейчас размывается между `request_id`, `clientId` и transport plumbing;
- при нашем инварианте активность должна определяться только текущим inference в рамках `conversation_id`.

Если у conversation может быть только один активный inference, то `conversation_id` должен быть единственным ключом для skip/cancel semantics.

## Product Rules

- `skip tools` относится только к текущему inference данной `conversation_id`.
- `skip tools` не отменяет conversation целиком и не отменяет финальный ответ модели.
- После `skip tools` уже запущенные tools должны завершаться быстро.
- После `skip tools` новые tools в рамках этого inference не должны стартовать.
- `cancel inference` всегда каскадно останавливает все in-flight и pending tool executions для этой `conversation_id`.
- Для пользователя это не ошибка.
- Для search-like tools результат должен быть empty/neutral (`no_results`, пустой список и т.п.).
- User-facing per-tool cancel не нужен.

## Ownership Model

- `conversation_id` — единственный owner skip state.
- `response_id` может остаться для корреляции конкретного inference run, логов и transport.
- `request_id` — только wire correlation для `tool.execute.request/result`.
- `clientId` — только routing до сокета.

`request_id` и `clientId` не должны быть источником бизнес-истины для skip semantics.

## Target Behavior

### Local path

- Пользователь нажимает `skip`.
- Runtime помечает текущий inference этой `conversation_id` как `skip tools`.
- Все in-flight local tools для этой conversation быстро завершаются neutral outcome.
- Следующие tool calls в том же inference сразу short-circuit в neutral outcome.
- LLM продолжает inference без дальнейших tools.

### Remote path

- Пользователь нажимает `skip` на client.
- Client сразу локально отменяет свои pending/in-flight tool executions для этой `conversation_id`, если они были вызваны server.
- Client параллельно отправляет на server conversation-level событие skip.
- Server, получив skip, помечает текущий inference этой `conversation_id` как `skip tools`.
- Server сам отменяет свои local tools для этой conversation и перестаёт запускать новые.
- Если есть remote tool executions на других клиентах, server отправляет им тот же conversation-level skip.

Ключевая идея:
- не server шлёт клиенту request-scoped cancel как primary source of truth;
- каждый runtime сам отменяет свои local tools по conversation-level skip;
- между runtime ходит именно conversation-level skip signal.

## Non-Goals

- User-facing cancel конкретной tool.
- Revoke active tools при изменении enabled/disabled tool set.
- Отдельная бизнес-сущность “cancel tool request”.
- Расширение этого шага на полный UI/voice UX вокруг кнопки `skip`.

## Protocol Direction

Нужен новый conversation-level event для skip tools.

Рабочее направление:
- `conversation.tools.skip`

Свойства:
- `conversation_id`
- опционально `response_id`, если нужен дополнительный guard для stale events

Не нужен payload уровня:
- `tool_call_id`
- `tool_name`
- `request_id`

Эти поля относятся к transport-level tool execution, а не к product intent `skip all tools for current inference`.

## Runtime Direction

Нужен inference-scoped flag/state:
- `skip tools` для активной `conversation_id`

Этот state должен проверяться:
- перед запуском каждой следующей tool;
- внутри in-flight tool execution, чтобы завершаться быстро;
- в local и remote paths одинаково.

## Tool Outcome Rules

При skip tools executor должен возвращать neutral outcome, а не fatal error.

Примеры:
- `nearby_places` -> `status = "no_results"`, `places = []`
- search/list tools -> пустой список / empty result
- для tools, где empty result неестественен, нужен отдельный neutral contract, но тоже без fatal inference failure

## Migration Notes

- Текущий `tool.execute.cancel` не является целевой моделью и должен быть удалён.
- Conversation-level skip должен заменить request-scoped cancel semantics.
- Request-scoped cancel plumbing не должно оставаться как hidden fallback после перехода.

## Checklist

- [ ] Удалить `tool.execute.cancel` из целевого runtime/protocol design.
- [x] Зафиксировать conversation-level skip contract и event shape.
- [x] Ввести runtime state `skip tools` для активной `conversation_id`.
- [x] Сделать short-circuit новых tool calls в текущем inference после skip.
- [x] Сделать fast neutral completion для in-flight local tools после skip.
- [x] Сделать fast neutral completion для in-flight remote tools после skip.
- [x] Перевести remote propagation с request-scoped cancel на conversation-level skip event.
- [x] Убедиться, что client при skip сам отменяет свои локальные tool executions для этой conversation без ожидания server-side cancel request.
- [x] Убедиться, что server при skip сам отменяет свои локальные tools и не запускает новые tool calls в том же inference.
- [x] Привести local и remote behavior к одинаковой semantics.

## Acceptance

- `skip tools` работает на уровне текущего inference и привязан только к `conversation_id`.
- Пользователь не видит фатальную ошибку из-за skip.
- После skip ответ модели приходит без дальнейших tool calls.
- Local и remote tool execution paths ведут себя одинаково.
- Изменение набора tools не отменяет уже идущие executions.
- `tool.execute.cancel` отсутствует в целевом дизайне.
