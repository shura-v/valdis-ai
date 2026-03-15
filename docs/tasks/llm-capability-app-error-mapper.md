# LlmCapabilityAppErrorMapper Removal

Статус: активная архитектурная задача.

## Контекст

- `LlmCapabilityAppErrorMapper` появился как промежуточный слой для capability/provider errors.
- Сейчас он смешивает две разные ответственности:
  - ingest внешних capability/provider errors в `AppError`;
  - transport formatting в `RealtimeErrorPayload`.
- Это делает mapper скрытым центром error semantics и держит Apple Foundation и другие capability paths на legacy wiring.

## Цель

- Убрать `LlmCapabilityAppErrorMapper` из целевой архитектуры полностью.
- Перевести capability paths на прямой `AppError` flow.
- Оставить transport serialization тупым слоем `AppError -> RealtimeErrorPayload`, без provider/capability mapping.

## Инкременты

### 1. Compatibility shim

- [x] Сузить `LlmCapabilityAppErrorMapper` до compatibility shim: первым делом распознавать raw `AppError`, не придумывать новую semantics поверх него.

### 2. Serializer split

- [x] Перестать использовать `LlmCapabilityAppErrorMapper.realtimePayload(for:)` как общий serializer для tools/runtime path.
- [x] Вынести serialization `AppError -> RealtimeErrorPayload` в отдельный тупой transport helper без provider/capability mapping.

### 3. Capability migration

- [x] Перевести Apple Foundation и остальные capability paths на прямой `AppError` flow без обязательного прохода через `LlmCapabilityAppErrorMapper`.

### 4. Removal

- [x] После этого удалить `LlmCapabilityAppErrorMapper` целиком.

## Acceptance

- Capability/provider boundaries переводят внешние ошибки в `AppError` на месте.
- Tools/runtime/provider loop дальше живут только на `AppError`.
- `RealtimeErrorPayload` строится из уже готового `AppError`, а не через общий error-mapper.
- `LlmCapabilityAppErrorMapper` удалён из кодовой базы.
