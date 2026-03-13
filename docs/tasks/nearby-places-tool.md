# `nearby_places` Tool Runtime

## Goal

Реализовать первый реальный tool `nearby_places` поверх уже готового tool-loop runtime:

- первым инкрементом включить системный permission request при активации `nearby_places` toggle
- подключить live executor для `nearby_places`
- определить стабильный input/output contract
- реализовать nearby places без внешних библиотек
- довести хотя бы один provider path до end-to-end успешного tool loop

## Research Notes

Что можно использовать без внешних SDK:

- `CoreLocation`
  источник текущих координат пользователя, permission flow, accuracy/status.
- `MapKit` + `MKLocalSearch`
  поиск nearby places по query/category/radius; подходит для structured tool result.
- `CLGeocoder`
  подходит для reverse geocoding адреса, но не для списка nearby POI; не считать его заменой places search.

Что важно зафиксировать:

- Nearby places без внешних библиотек возможны только через системный Apple stack, но это не offline feature:
  `MKLocalSearch` зависит от Apple Maps backend и требует сеть.
- Для permission model текущий product scope сознательно требует `always` authorization, а не только foreground `when in use`:
  в background voice mode пользователь должен иметь возможность спросить что-то вроде `What is nearby?`, и `nearby_places` tool должна оставаться доступной для такого сценария.
- Silent fallback недопустим:
  denied permissions, missing location, network failure и empty results должны возвращаться как явные controlled errors/result states.

## Scope

### 1. Permission gating from settings

- [x] При включении `nearby_places` toggle запускать системный запрос location permissions.
- [x] Для app-level settings/health flow все неуспешные permission states (`notDetermined`, `restricted`, `denied`) считать denied-like failure: не делать rollback toggle в `off`, а показывать явное warning/error состояние о недостающем доступе.
- [x] На старте приложения и при возврате из системных Settings заново проверять permission status и пересчитывать availability `nearby_places`.
- [x] Health check должен отражать, что `nearby_places` недоступна из-за missing permissions, а не считать её silently enabled/healthy.
- [x] Не расширять этот инкремент до live executor, schema и `InferenceRunner` wiring.

### 2. Tool wiring

- [ ] Подключить live executor для `nearby_places` вместо stub path.
- [ ] Зарегистрировать `nearby_places` в tool registry/dispatch по `ToolDefinitionDTO.name`.
- [ ] Зафиксировать stable input/output schema для `nearby_places`.
- [ ] Добавить targeted tests на executor wiring и schema validation.

### 3. Nearby places

- [ ] Реализовать nearby places search через `MapKit` / `MKLocalSearch` без внешних библиотек.
- [ ] Зафиксировать input contract для nearby search:
  `query` / `category`, `radiusMeters`, `limit`, optional origin override.
- [ ] Зафиксировать output contract:
  name, address/title, coordinates, distanceMeters, category hints, source metadata.
- [ ] Зафиксировать поведение для no-network / no-results / invalid radius / missing location.
- [ ] Добавить targeted tests на query building и mapping `MKMapItem` -> tool result payload.

### 4. End-to-end loop

- [ ] Протянуть `nearby_places` tool через `InferenceRunner` tool loop до успешного append-back и финального assistant completion хотя бы для одного local provider.
- [ ] Добавить regression test на полный `toolCall -> execute(nearby_places) -> append-back -> completed`.
- [ ] Провести ручную проверку provider path, который используется как основной для первой live валидации.

## Out of Scope

- Произвольный каталог tools beyond `nearby_places`.
- Интеграция сторонних POI SDK или сторонних maps providers.
- Offline nearby places dataset.
- Product/UI polishing beyond runtime correctness.

## Acceptance

- `nearby_places` больше не идёт в `toolExecutionUnavailable` на live path.
- Runtime умеет успешно выполнять хотя бы один реальный `nearby_places` tool call end-to-end.
- `nearby_places` использует только системные Apple frameworks (`CoreLocation`, `MapKit`) без внешних библиотек.
- Nearby search явно документирован как network-dependent capability.
- Ошибки permission/network/no-results не скрываются fallback-логикой и возвращаются как controlled outcomes.
