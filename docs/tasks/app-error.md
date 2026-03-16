# AppError rewrite

## Контекст
- Сейчас в приложении всё ещё живут parallel error languages: `CapabilityError`, `ProviderError`, `TransportError`, `InferenceSessionsError`, facet-specific errors, raw `localizedDescription`, `String(describing: error)` и отдельные event payload contracts.
- Из-за этого один и тот же сбой по-разному течёт через runtime, transport, reducers и UI: где-то как typed error, где-то как строка, где-то как случайный enum case name.
- Это ломает главный инвариант: в app/runtime code должен существовать один user-facing/runtime error contract, и это `AppError`.

## Новая стратегия
- Мы не строим адаптеры между старыми error types.
- Мы не поддерживаем долгоживущие “compat” error families рядом с `AppError`.
- Мы не делаем общий слой “перевода всего во всё”.
- Мы поочерёдно выбираем одну error-family, полностью выпиливаем её из app/runtime paths, и переводим источники throw/catch/storage/UI на `AppError`.
- После завершения шага старый error type либо удаляется полностью, либо остаётся только как boundary input извне системы, если это действительно platform/framework error.

## Главный инвариант
- Внутри app/runtime code ошибки выражаются только через `AppError`.
- UI, reducers, facets, sessions, runtime orchestration, persistence-facing state и realtime payload serialization не должны оперировать своими параллельными user-facing error types.
- Любой typed error вне `AppError` допустим только как:
  - внешний boundary input от framework/system/server library;
  - очень локальный internal helper, который не пересекает boundary и не участвует в user-facing contract.
- Если ошибка может дойти до UI, persisted state, event payload, reducer state, session state или feature action, это уже `AppError`.

## Что меняем концептуально

### 1. Не адаптировать старые ошибки, а сносить их
- Формулировка “добавить адаптер `AppError.from(SomeLegacyError)`” больше не является целью сама по себе.
- Допустим только временный boundary ingest для внешнего input, который мы ещё не контролируем.
- Для наших собственных app/runtime error types целевая стратегия другая:
  - заменить throw sites на `AppError`;
  - заменить catch/switch sites на `AppErrorCode`;
  - убрать legacy error enum/struct;
  - убрать тесты, которые привязаны к legacy error contract;
  - переписать тесты на `AppError`.

### 2. Не прятать transport проблемы в inference namespace
- Недоступность сервера, потеря сокета, handshake failure, timeout транспорта, refusal соединения, TLS проблемы, network reachability не являются inference errors.
- Такие кейсы должны жить в `network.*` или `realtime.*` в зависимости от уровня сбоя.
- Нельзя кодировать “server unavailable” как `inference.*` только потому, что ошибка всплыла во время inference flow.
- Это правило относится только к transport/connectivity semantics. Оно не означает, что все legacy error families нужно маппить в `network.*` / `realtime.*`.
- `inference.*` используется только для model/runtime semantics:
  - cancelled;
  - stream ended early;
  - tool loop/tool execution;
  - refusal;
  - guardrail;
  - unsupported language;
  - decoding/model semantics;
  - assets unavailable;
  - rate limits и прочие execution semantics.

### 3. User-facing текст не строим из произвольного `Error`
- `String(describing: error)` не должен участвовать в user-facing flows.
- `localizedDescription`/`errorDescription` допускаются только на boundary ingest, где они сразу превращаются в `AppError`.
- UI должен видеть `AppError.summary` и `AppError.recovery`, а не случайный текст исходной ошибки.

## Цель
- Полностью перевести app/runtime code на `AppError` как единственный runtime/user-facing contract.
- По шагам выпилить все текущие non-`AppError` error families.
- Развести namespace semantics так, чтобы transport/network failures не маскировались под inference/provider failures.

## Правила namespace

### `network.*`
- Чистые сетевые сбои нижнего уровня:
  - unreachable;
  - timed out;
  - connection lost;
  - TLS failure.
- Если проблема в reachability/connectivity, это кандидат в `network.*`, а не `provider.*`.

### `realtime.*`
- Server-backed transport/session protocol failures:
  - websocket not connected;
  - handshake bad response;
  - connection refused;
  - unsupported event;
  - protocol mismatch;
  - invalid envelope/payload;
  - server-backed request/session failures на realtime слое.
- Если сбой возник на websocket/realtime contract boundary, он должен жить здесь, а не в `provider.*` и не в `inference.*`.

### `provider.*`
- Только provider-specific setup/contract/configuration failures:
  - misconfigured;
  - api key missing;
  - invalid base URL;
  - invalid response;
  - empty model list;
  - empty assistant content;
  - credential unavailable;
  - capability unavailable только когда речь именно про runtime/provider availability, а не про сетевую недоступность хоста.
- Нельзя складывать сюда transport disconnect, handshake timeout, socket refusal, server unreachable.

### `inference.*`
- Только execution/model semantics:
  - cancelled;
  - stream ended early;
  - tool loop/tool execution;
  - refusal;
  - guardrail violation;
  - unsupported language;
  - decoding failure;
  - assets unavailable;
  - concurrent requests;
  - rate limited.
- Недоступность сервера, неготовность транспорта, потеря сокета, отказ соединения сюда не относятся.

### `attachment.*`
- Только attachment/image pipeline.

### `unknown`
- Только финальный fallback.
- Если конкретная боль понятна и повторяется, нужно добавлять scoped case, а не жить на `unknown`.

## Boundary policy

### Что может существовать вне `AppError`
- `URLError`
- `DecodingError`
- `Abort`
- framework/system-native errors
- raw server-library/platform errors

### Что делаем на boundary
- Сразу ingest в `AppError`.
- Сохраняем `underlying` и `details` только для диагностики.
- Не тащим raw error дальше в reducers/facets/UI.

### Что запрещено
- строить рабочую error-semantics на `NSError`/`URLError`/custom legacy errors глубже boundary;
- добавлять новые parallel error enums для app/runtime semantics;
- оставлять старые domain errors как “ещё один transport format” для UI.

## Порядок миграции

### Принцип шага
- Один шаг = одна error-family.
- Для выбранной семьи делаем полный проход:
  - найти все throw sites;
  - найти все catch/switch/use sites;
  - заменить на `AppError`;
  - перевести tests;
  - удалить legacy error type или убрать его из app/runtime contract.
- Не делаем полу-миграцию, где источник уже кидает `AppError`, а downstream всё ещё ждёт старый error enum.
- Для каждой family сначала разбираем cases по реальной семантике:
  - transport/connectivity -> `network.*` / `realtime.*`;
  - provider setup/contract -> `provider.*`;
  - model/runtime execution -> `inference.*`;
  - attachment/data/persistence/device-specific cases -> свои namespace/scoped cases.
- Нельзя заранее предполагать, что вся family целиком живёт в одном namespace.

### Definition of done для каждого шага
- В production code нет throw/catch/switch по legacy error family вне boundary.
- UI/reducer/session state не хранят legacy error family.
- Tests не ожидают legacy error family как user-facing/runtime contract.
- Нет `String(describing: error)` или `localizedDescription` в user-facing path, который заменял бы typed contract.
- Старый error type удалён или остался только на внешней границе, если его невозможно контролировать.

## Очередь выпила non-AppError ошибок

### Приоритет 0. User-facing протечки
- [ ] Убрать все user-facing `String(describing: error)`/`localizedDescription` из chat/setup/audio/speech/history flows.
- [ ] Убедиться, что reducers/features передают в UI только `AppError` или derived `summary/recovery`.
- [ ] Убрать строковые эвристики, которые выбирают текст ошибки вместо typed `AppError`.

### Приоритет 1. Session / transport / inference orchestration
- [x] Полностью выпилить `InferenceSessionsError` как отдельный runtime error type и перевести его источники/потребителей на `AppError`.
- [x] Разнести бывшие `InferenceSessionsError` semantics по правильным namespace: transport/server availability -> `network.*` / `realtime.*`, не оставляя эти кейсы в `inference.*`.
- [ ] Полностью выпилить `TransportError` из app/runtime contract, оставив только boundary ingest где необходимо.
- [ ] Полностью выпилить `CapabilitySessionRegistryError` из user-facing/runtime flows.
- [ ] Полностью выпилить `RealtimeRoutesError` из app/runtime contract.
- [ ] Полностью выпилить `RealtimeServerError` из app/runtime contract.

### Приоритет 2. Provider / capability families
- [ ] Полностью выпилить `ProviderError` из transport/TTS/provisioning/runtime paths.
- [ ] Полностью выпилить `CapabilityError` из UI/domain transport; если capability layer ещё временно использует его локально, он не должен пересекать boundary наружу.

### Приоритет 3. Conversation / facet families
- [ ] Полностью выпилить `LocalMessageFacetError`.
- [ ] Полностью выпилить `LocalConversationsFacetError`.
- [ ] Полностью выпилить `ServerBackedMessageFacetError`.

### Приоритет 4. History / attachment families
- [ ] Полностью выпилить `SyncError` / `HistorySyncError`.
- [ ] Полностью выпилить `AttachmentUploadClientError`.
- [ ] Полностью выпилить `AttachmentDownloadClientError`.
- [ ] Полностью выпилить `AttachmentBinaryResolverError`.
- [ ] Полностью выпилить `AttachmentPayloadEncodingError`.

### Приоритет 5. Setup / device-specific families
- [ ] Полностью выпилить `ServerBackedSetupError`.
- [ ] Полностью выпилить `RecordingPreparationError`.
- [ ] Полностью выпилить `AttachmentIngestError`.
- [ ] Полностью выпилить `KeychainError` из user-facing/runtime contract.

### Приоритет 6. Cancellation cleanup
- [ ] Убедиться, что raw `CancellationError` нигде не используется как user-facing/runtime contract и всегда ingestится в `AppError` на boundary.

## Рабочий чеклист для каждого legacy error type
- [ ] Собрать все `throw LegacyError`.
- [ ] Собрать все `catch LegacyError`, `as? LegacyError`, `switch` по legacy cases.
- [ ] Собрать все места, где legacy error превращается в строку.
- [ ] Определить корректный `AppErrorCode` namespace для каждого case.
- [ ] Если namespace недостаточно точный, добавить scoped `AppErrorCode` case.
- [ ] Заменить throw sites на `AppError`.
- [ ] Заменить catch/switch logic на `AppError` / `AppErrorCode`.
- [ ] Перевести reducers/state/event payloads/storage на `AppError`.
- [ ] Перевести тесты на `AppError`.
- [ ] Удалить legacy error type или ограничить его внешним boundary.

## Уроки этой итерации: как не повторить тот же цикл ревью

### Что ломало миграцию
- Самая болезненная ошибка была в попытке заменить legacy error family одним “умным” helper-ом, который сам угадывает семантику по неполному контексту.
- В случае `InferenceSessionsError` таким helper-ом стали общие builder-ы вида `inferenceSessionUnavailable(_ state: SessionState?, capability:)`.
- Это привело к серии регрессий:
  - local runtime ошибки начали выглядеть как `realtime` disconnect;
  - отсутствие provider стало выглядеть как transport outage;
  - provider mismatch стал выглядеть как recoverable reconnect;
  - handshake/TLS ошибки стали считаться recoverable в одном месте и hard failure в другом;
  - review ловил это по одному кейсу за раз, потому что generic helper скрывал различия между сценариями.

### Корневая причина
- `SessionState?`, `Error` или другой “обобщённый кусок состояния” почти никогда не содержит достаточно информации, чтобы корректно вывести user-facing/runtime semantics.
- Как только один helper начинает сам решать:
  - local это или remote;
  - provider missing это или provider mismatch;
  - runtime unavailable это или transport disconnect;
  - recoverable это или hard failure,
  он почти неизбежно начинает ошибаться на каких-то call sites.

### Что помогло
- Перестать делать один общий semantic mapper.
- Ввести явные builder-ы под конкретную domain-ситуацию:
  - local session unavailable;
  - local session not connected;
  - remote session unavailable;
  - remote session not connected;
  - remote provider mismatch.
- Вынести recoverability в единое правило на уровне `AppErrorCode`, чтобы разные orchestration paths не держали свои расходящиеся `switch`.
- Оставить compatibility wrappers только как временный слой для тестов/переезда, а не как целевую архитектуру.

### Обязательные инструкции для следующих подпунктов
- Не делай “универсальный helper”, который по `Error`, `SessionState?`, `ProviderSnapshot?` или другому неполному контексту сам угадывает итоговый `AppErrorCode`.
- Строй `AppError` в месте, где известна реальная domain-ситуация.
- Если call site знает, что это local runtime path, он обязан строить local/provider semantics и не должен выпускать `realtime.*`.
- Если call site знает, что это server-backed realtime path, он обязан строить `realtime.*` и не должен маскировать transport под `provider.*` или `inference.*`.
- Provider mismatch или stale request/state нельзя объявлять recoverable transport проблемой. Это отдельный hard-failure сценарий.
- Missing provider и provider mismatch не объединять в один `provider.unavailable`, если recovery у них разный.
- Если один и тот же вопрос “recoverable это или нет” нужен в нескольких местах, правило должно жить в одном общем API, а не копироваться `switch`-ами.
- Если для корректной семантики не хватает кода в `AppErrorCode`, нужно добавлять новый scoped case, а не впихивать сценарий в ближайший приблизительный код.
- Local paths не должны возвращать `network.*` или `realtime.*`, если там физически нет transport boundary.
- Transport/connectivity semantics не должны возвращаться как `provider.*` только потому, что сбой случился во время provider/inference flow.

### Практический порядок работы для будущих шагов
- Сначала разложить legacy family по domain-сценариям, а не по старым enum cases.
- Затем определить, какие explicit `AppError` builder-ы реально нужны для этих сценариев.
- Затем добавить недостающие scoped `AppErrorCode`.
- Затем вынести общий recoverability/routing policy в одно место.
- Только после этого переписывать throw/catch call sites.
- И только в самом конце оставлять временные compatibility wrappers, если они нужны для поэтапного перевода тестов.

### Сигналы, что шаг снова пошёл в неправильную сторону
- Появляется helper с сигнатурой вроде `from(error)`, `from(state)`, `sessionUnavailable(state?)`, который сам решает слишком много.
- Один и тот же `AppErrorCode` начинает означать и reconnect, и missing configuration, и stale state.
- Для одного и того же семейства появляются разные списки “recoverable codes” в разных файлах.
- Тесты начинают массово адаптироваться под новый generic helper вместо того, чтобы фиксировать явные domain-контракты.
- Review comments идут серией “этот кейс починили, но сломали соседний”. Это почти всегда означает, что semantics угадываются слишком поздно и слишком общо.

## Отдельный акцент: transport и server availability
- “Server unavailable”, “socket disconnected”, “connection refused”, “handshake failed”, “transport not ready”, “request timed out on websocket/http transport” не должны кодироваться как inference errors.
- Если inference flow не может стартовать, потому что сервер недоступен, это всё равно transport/network failure.
- Но это не правило “все legacy errors переводим в transport namespace”.
- Для каждой legacy family сначала нужно отделить transport cases от provider/runtime/data/device cases.
- Правильный ход:
  - определить реальную причину;
  - положить её в `network.*` или `realtime.*`;
  - только затем сериализовать/показать через `AppError`.
- Неправильный ход:
  - создавать `InferenceSessionsError.sessionUnavailable`;
  - маппить любой transport disconnect в `inference.*`;
  - подменять transport semantics общим “provider request failed”.

## Acceptance criteria
- В app/runtime code `AppError` является единственным runtime/user-facing error contract.
- Все текущие non-`AppError` families выпиливаются по одной, без сохранения parallel compatibility layers.
- Transport/server/network failures имеют свои `network.*` / `realtime.*` коды и не маскируются под `inference.*`.
- Остальные error semantics раскладываются по своим namespace/scoped cases, а не насильно сводятся к transport errors.
- UI показывает только `summary`/`recovery` из `AppError`.
- В user-facing flows отсутствуют raw `localizedDescription` и `String(describing: error)`.

## Примечания
- Добавляем новые `AppErrorCode` cases только по реальной боли и только в правильный namespace.
- `details` и `underlying` сохраняем для диагностики, но не делаем из них второй error contract.
- Если в конкретном шаге выясняется, что один legacy error type на самом деле смешивает transport и inference semantics, шаг должен сначала разрезать semantics по правильным `AppErrorCode`, а уже потом удалять legacy type.
