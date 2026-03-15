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
  модель должна отвечать на configured language, keep place names recognizable и adapt address phrasing to the response language without changing factual address details.

### Search Strategy Direction

`MKLocalSearch` не гарантирует жёсткий nearby bounding box для free-form query, поэтому целевая стратегия должна быть dual-search with deterministic concatenation:

- если `category` нормализуется в поддержанный `MKPointOfInterestCategory`, запускаем `MKLocalPointsOfInterestRequest`
- если присутствует `query`, отдельно запускаем `MKLocalSearch`
- оба search path используют один и тот же диапазон `min_radius_meters ... max_radius_meters`
- оба набора кандидатов жёстко фильтруются по `distance` внутри диапазона до merge
- итог наружу отдаётся как один combined nearby list, а не как два сырых списка для модели
- combined list собирается детерминированно: до 6 результатов из category-aware path, затем до 4 результатов из text path
- `category` не заменяет `query`, а даёт category-aware nearby source
- `query` не заменяет `category`, а даёт text search source для exact-name и free-form intent

Модель должна понимать:

- `category` передаётся только коротким английским label
- `query` формируется на текущем системном языке ОС пользователя
- если intent можно выразить category-like запросом, нужно передавать `category`
- `query` остаётся допустимым и полезным даже при наличии `category`, потому что search runtime использует оба источника

Language source-of-truth для `query` относится не к prompt contract, а к runtime/integration contract:

- язык `query` должен браться из текущей ОС пользователя
- это не `AppSettings` language
- это не язык финального ответа модели

### Full Category Set

Для category-first path делаем полный whitelist по текущему surface `MKPointOfInterestCategory` в SDK, а не урезанный practical subset.

Текущий полный список категорий, который должен поддерживаться нашим category mapping:

- `animal_service` -> `.animalService`
- `airport` -> `.airport`
- `amusement_park` -> `.amusementPark`
- `aquarium` -> `.aquarium`
- `atm` -> `.atm`
- `automotive_repair` -> `.automotiveRepair`
- `bakery` -> `.bakery`
- `bank` -> `.bank`
- `baseball` -> `.baseball`
- `basketball` -> `.basketball`
- `beach` -> `.beach`
- `beauty` -> `.beauty`
- `bowling` -> `.bowling`
- `brewery` -> `.brewery`
- `cafe` -> `.cafe`
- `campground` -> `.campground`
- `car_rental` -> `.carRental`
- `castle` -> `.castle`
- `convention_center` -> `.conventionCenter`
- `distillery` -> `.distillery`
- `ev_charger` -> `.evCharger`
- `fairground` -> `.fairground`
- `fire_station` -> `.fireStation`
- `fishing` -> `.fishing`
- `fitness_center` -> `.fitnessCenter`
- `food_market` -> `.foodMarket`
- `grocery` -> `.foodMarket`
- `fortress` -> `.fortress`
- `gas_station` -> `.gasStation`
- `golf` -> `.golf`
- `go_kart` -> `.goKart`
- `hiking` -> `.hiking`
- `hospital` -> `.hospital`
- `hotel` -> `.hotel`
- `kayaking` -> `.kayaking`
- `landmark` -> `.landmark`
- `laundry` -> `.laundry`
- `library` -> `.library`
- `mailbox` -> `.mailbox`
- `marina` -> `.marina`
- `mini_golf` -> `.miniGolf`
- `movie_theater` -> `.movieTheater`
- `museum` -> `.museum`
- `music_venue` -> `.musicVenue`
- `national_monument` -> `.nationalMonument`
- `national_park` -> `.nationalPark`
- `nightlife` -> `.nightlife`
- `park` -> `.park`
- `parking` -> `.parking`
- `pharmacy` -> `.pharmacy`
- `planetarium` -> `.planetarium`
- `police` -> `.police`
- `post_office` -> `.postOffice`
- `public_transport` -> `.publicTransport`
- `restaurant` -> `.restaurant`
- `restroom` -> `.restroom`
- `rock_climbing` -> `.rockClimbing`
- `rv_park` -> `.rvPark`
- `school` -> `.school`
- `skate_park` -> `.skatePark`
- `skating` -> `.skating`
- `skiing` -> `.skiing`
- `soccer` -> `.soccer`
- `spa` -> `.spa`
- `stadium` -> `.stadium`
- `store` -> `.store`
- `surfing` -> `.surfing`
- `swimming` -> `.swimming`
- `tennis` -> `.tennis`
- `theater` -> `.theater`
- `university` -> `.university`
- `volleyball` -> `.volleyball`
- `winery` -> `.winery`
- `zoo` -> `.zoo`

Если category не входит в whitelist:

- не фейлить tool call
- не invent-ить mapping
- просто пропустить category-aware path и использовать только `MKLocalSearch`

### Next Implementation Steps

Чтобы не потерять текущий план, следующий инкремент должен идти так:

1. Расширить `category` mapping до полного SDK whitelist.
2. Сделать `MKLocalPointsOfInterestRequest` category-aware path для поддержанных category labels.
3. Запускать `MKLocalSearch` как отдельный text path, если присутствует `query`.
4. Перестать склеивать `query + category` в один `naturalLanguageQuery`.
5. Сохранить жёсткий post-filter по `min_radius_meters ... max_radius_meters` для POI path и text path до merge.
6. Добавить deterministic concatenation: 6 из category path, 4 из text path.
7. Держать raw candidate logging до фильтра для обеих стратегий.
8. Обновить prompt instruction так, чтобы dual-search semantics была отражена явно и без двусмысленности.
9. Добавить targeted tests на:
   - mapping category label -> `MKPointOfInterestCategory`
   - category path + text path launch semantics
   - deterministic concatenation 6+4
   - radius filtering поверх обеих стратегий

### Category-First Follow-Up Checklist

- [x] Явно зафиксировать в prompt contract, что `category` передаётся только коротким английским label.
- [x] Явно зафиксировать в prompt contract, что `query` передаётся на текущем системном языке ОС пользователя.
- [x] Зафиксировать в runtime/integration contract, что язык `query` берётся из текущей ОС пользователя, а не из `AppSettings` language и не из языка финального ответа.
- [x] Расширить `category` mapping до полного whitelist `MKPointOfInterestCategory`.
- [x] Сделать `MKLocalPointsOfInterestRequest` category-aware path для поддержанных category labels.
- [x] Запускать `MKLocalSearch` как отдельный text path, если присутствует `query`.
- [x] Перестать склеивать `query + category` в один `naturalLanguageQuery`.
- [x] Сохранить жёсткий post-filter по `min_radius_meters ... max_radius_meters` для POI path и text path до merge.
- [x] Добавить deterministic concatenation: 6 из category path, 4 из text path.
- [x] Держать raw candidate logging до фильтра для обеих search strategies.
- [x] Добавить targeted tests на mapping category label -> `MKPointOfInterestCategory`.
- [x] Добавить targeted tests на category path + text path launch semantics.
- [x] Добавить targeted tests на deterministic concatenation 6+4.
- [x] Добавить targeted tests на radius filtering поверх обеих search strategies.

## Contract

### Input

V1 contract намеренно минимальный и одинаковый для обычных provider paths и `FoundationModels`:

- JSON object
- обязательный аргумент: `query`
- optional hint: `category`
- optional `min_radius_meters` with default 0
- optional `max_radius_meters` with default 1000
- без `latitude` / `longitude`
- без `origin override`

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
    },
    "min_radius_meters": {
      "type": "number",
      "description": "Optional minimum nearby radius in meters. Defaults to 0."
    },
    "max_radius_meters": {
      "type": "number",
      "description": "Optional maximum nearby radius in meters. Defaults to 1000."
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

- `name` обязателен; `address` включаем только когда он реально доступен из системного search result.
- `latitude` / `longitude` не включаем в публичный tool contract.
- `MKMapItem` / `MKPlacemark` остаются internal canonical source, но не публичным JSON contract.
- recoverable permission/location/network/timeouts идут в явный `status = error` variant, а не в fake success-output.
- invalid input возвращается как controlled `status = error` outcome, а не валит весь inference.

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
- [x] Реализовать nearby places search через `MKLocalSearch` без внешних библиотек.
- [x] Использовать `MKMapItem` / `MKPlacemark` как canonical internal result source.
- [x] Нормализовать `MKMapItem` в компактный LLM-facing payload:
  `name`, `address`, `distance_meters`, optional `category`.
- [x] Зафиксировать поведение для invalid/empty query.
- [x] Зафиксировать поведение для denied/restricted/not-determined authorization на live execution path.
- [x] Зафиксировать поведение для missing location fix.
- [x] Зафиксировать поведение для no-network / search failure.
- [x] Зафиксировать поведение для `no_results`.
- [x] Добавить targeted tests на query validation и mapping `MKMapItem` -> tool result payload.

### 4. Prompt and language behavior

- [x] Добавить tool-specific instruction в system prompt assembly для nearby results.
  - [x] Отдельным инкрементом убрать `criticality` из `ToolDefinitionDTO` / `ToolExecutionPolicyDTO`, оставить в policy только `timeout_seconds`.
  - [x] Ввести единый tool-level failure contract, где каждая тулза на boundary возвращает один из исходов: `success`, `recoverable(result)`, `fatal(appError)`.
  - [x] Перевести `InferenceRunner` / `AppleFoundationToolAdapter` / related transport path на новый contract, чтобы runtime только исполнял lifecycle (`timeout`, `cancel`, append-back), но не решал recoverable/fatal через общий `AppError` switch.
- [x] Зафиксировать prompt rule:
  answer in the configured language, keep place names recognizable, adapt address phrasing to the response language without changing factual address details, do not invent missing details.
- [x] Проверить, что это правило не зашивается в `ToolDefinitionDTO.description` и не попадает в schema.

### 5. End-to-end loop

- [x] Протянуть `nearby_places` tool через `InferenceRunner` tool loop до успешного append-back и финального assistant completion хотя бы для одного local provider.
- [x] Добавить regression test на полный `toolCall -> execute(nearby_places) -> append-back -> completed`.
- [x] Провести ручную проверку первого live provider path.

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
