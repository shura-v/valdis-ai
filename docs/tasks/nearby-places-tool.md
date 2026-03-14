# `nearby_places` Tool Runtime

## Goal

Довести `nearby_places` до первого реального useful place search поверх уже готового tool-loop runtime:

- permission gating уже работает и остаётся без расширения в этой задаче
- tool surface уже переименован из `location` в `nearby_places`
- следующий шаг: зафиксировать полезный place-search contract, реализовать live search через системный Apple stack и довести хотя бы один provider path до end-to-end append-back

## Current State

Что уже сделано:

- `nearby_places` зарегистрирован как user-facing tool surface в catalog / setup UI / provider payloads / tests.
- live dispatch по `ToolDefinitionDTO.name == nearby_places` уже подключён.
- текущий executor всё ещё stub: принимает пустой object и возвращает захардкоженную строку.
- permission model и setup health остаются завязаны на существующий `LocationAuthorization` flow и не требуют отдельной переработки в рамках этой задачи.

## Implementation Notes

Базовый стек без внешних SDK:

- `CLLocationManager`
  one-shot location fix для текущей позиции; это internal origin, а не отдельный user-facing tool result.
- `MKLocalSearch`
  основной nearby search runtime.
- `MKMapItem` / `MKPlacemark`
  canonical internal result source.

Важно зафиксировать:

- Nearby search через Apple stack network-dependent:
  `MKLocalSearch` зависит от Apple Maps backend и не является offline feature.
- `nearby_places` нужен как useful place search, а не как generic current-location dump.
- Silent fallback недопустим:
  denied permissions, missing location, network failure и invalid input идут в controlled error path.
- `no_results` допустим как нормальный structured success-result, а не как ошибка.
- Tool output должен быть language-neutral.
  Язык финального ответа обеспечивается system prompt assembly, а не tool schema.
- Для nearby results нужна отдельная prompt-level instruction:
  модель должна отвечать на configured language, keep place names recognizable и adapt address wording when helpful.

## Contract

### Input

V1 contract намеренно минимальный и одинаковый для обычных provider paths и `FoundationModels`:

- JSON object
- обязательный аргумент: `query`
- optional hint: `category`
- без `latitude` / `longitude`
- без `origin override`
- без `radius` / `limit` в первом live инкременте

`category` не открывает отдельный режим поиска и не заменяет `query`.
Это только дополнительное сужение intent-а, например:

- `query = "coffee"`, `category = "cafe"`
- `query = "museum"`, `category = "art"`

Если `category` отсутствует, это валидный и нормальный contract.

Черновой shape:

```json
{
  "type": "object",
  "properties": {
    "query": {
      "type": "string",
      "description": "What to look for nearby, for example coffee, pharmacy, grocery store, museum, park."
    },
    "category": {
      "type": "string",
      "description": "Optional place category hint that narrows the search, for example cafe, pharmacy, grocery, museum, park."
    }
  },
  "required": ["query"],
  "additionalProperties": false
}
```

### Output

Tool должен возвращать structured object, а не plain string.

V1 shape:

```json
{
  "status": "ok",
  "query": "coffee",
  "places": [
    {
      "name": "Skuratov Coffee",
      "address": "Tverskaya St 7",
      "distance_meters": 180,
      "category": "cafe"
    }
  ]
}
```

Допустимый empty-success:

```json
{
  "status": "no_results",
  "query": "coffee",
  "places": []
}
```

Recoverable error-result:

```json
{
  "status": "error",
  "error": {
    "code": "location.permission_denied",
    "message": "Location access is denied. Allow location access and try again."
  }
}
```

Правила:

- `name` и `address` выходят как display fields для LLM-facing ответа.
- `latitude` / `longitude` не включаем в публичный tool contract.
- `MKMapItem` / `MKPlacemark` остаются internal canonical source, но не публичным JSON contract.
- recoverable permission/location/network/timeouts идут в явный `status = error` variant, а не в fake success-output.
- invalid input остаётся controlled failure path, а не tool result.

## Scope

### 1. Permission gating from settings

- [x] При включении `nearby_places` toggle запускать системный запрос location permissions.
- [x] Для app-level settings/health flow все неуспешные permission states (`notDetermined`, `restricted`, `denied`) считать denied-like failure: не делать rollback toggle в `off`, а показывать явное warning/error состояние о недостающем доступе.
- [x] На старте приложения и при возврате из системных Settings заново проверять permission status и пересчитывать availability `nearby_places`.
- [x] Health check должен отражать, что `nearby_places` недоступна из-за missing permissions, а не считать её silently enabled/healthy.
- [x] Не расширять этот инкремент до live executor, schema и `InferenceRunner` wiring.

### 2. Tool wiring

- [x] Подключить live executor для `nearby_places` вместо stub-only dispatch path.
- [x] Зарегистрировать `nearby_places` в tool registry/dispatch по `ToolDefinitionDTO.name`.
- [x] Зафиксировать stable input schema для `nearby_places` как object с обязательным `query` и optional `category`.
- [x] Зафиксировать stable output schema для `nearby_places` как structured nearby places payload.
- [x] Обновить executor validation под contract `query + optional category` вместо empty-object stub.
- [x] Держать focused tests на rename/live wiring для provider payloads и tool dispatch.
- [x] Добавить targeted tests именно на новую schema validation и structured output contract.

### 3. Nearby places runtime

- [x] Реализовать one-shot current-location fix через `CLLocationManager`.
- [ ] Реализовать nearby places search через `MKLocalSearch` без внешних библиотек.
- [ ] Использовать `MKMapItem` / `MKPlacemark` как canonical internal result source.
- [ ] Нормализовать `MKMapItem` в компактный LLM-facing payload:
  `name`, `address`, `distance_meters`, optional `category`.
- [ ] Зафиксировать поведение для invalid/empty query.
- [ ] Зафиксировать поведение для denied/restricted/not-determined authorization на live execution path.
- [ ] Зафиксировать поведение для missing location fix.
- [ ] Зафиксировать поведение для no-network / search failure.
- [ ] Зафиксировать поведение для `no_results`.
- [ ] Добавить targeted tests на query validation и mapping `MKMapItem` -> tool result payload.

### 4. Prompt and language behavior

- [x] Добавить tool-specific instruction в system prompt assembly для nearby results.
  - [x] Отдельным инкрементом убрать `criticality` из `ToolDefinitionDTO` / `ToolExecutionPolicyDTO`, оставить в policy только `timeout_seconds`.
  - [x] Ввести единый tool-level failure contract, где каждая тулза на boundary возвращает один из исходов: `success`, `recoverable(result)`, `fatal(appError)`.
  - [x] Перевести `InferenceRunner` / `AppleFoundationToolAdapter` / related transport path на новый contract, чтобы runtime только исполнял lifecycle (`timeout`, `cancel`, append-back), но не решал recoverable/fatal через общий `AppError` switch.
  - [ ] Перевести `nearby_places` на новый contract как первый live пример и использовать этот же pattern для всех следующих тулзов без исключений.
    Remaining scope: `nearby_places` ещё не доведён до согласованного client-owned lifecycle contract, где `client.tools.updated` и capability revoke отменяют активный cascade сверху, admission идёт по advertised snapshot, а live execution semantics завершены.
- [ ] Зафиксировать prompt rule:
  answer in the configured language, keep place names recognizable, adapt address wording when helpful, do not invent missing details.
- [ ] Проверить, что это правило не зашивается в `ToolDefinitionDTO.description` и не попадает в schema.

### 5. End-to-end loop

- [ ] Протянуть `nearby_places` tool через `InferenceRunner` tool loop до успешного append-back и финального assistant completion хотя бы для одного local provider.
- [ ] Добавить regression test на полный `toolCall -> execute(nearby_places) -> append-back -> completed`.
- [ ] Провести ручную проверку первого live provider path.

## Out of Scope

- Отдельный user-facing tool для `current location`.
- Произвольный каталог tools beyond `nearby_places`.
- Интеграция сторонних POI SDK или сторонних maps providers.
- Offline nearby places dataset.
- Product/UI polishing beyond runtime correctness.

## Acceptance

- `nearby_places` больше не идёт в `toolExecutionUnavailable` на live path.
- Tool contract одинаково работает для обычных provider tool payloads и для `FoundationModels`.
- Runtime умеет успешно выполнять хотя бы один реальный `nearby_places` tool call end-to-end.
- `nearby_places` использует только системные Apple frameworks (`CoreLocation`, `MapKit`) без внешних библиотек.
- Nearby search явно документирован как network-dependent capability.
- Tool output не содержит raw coordinates в публичном contract.
- Язык финального ответа обеспечивается prompt assembly, а не tool schema/output.
- Ошибки permission/network/no-results не скрываются fallback-логикой и возвращаются как controlled outcomes.
