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

### 4. Для capability-specific UX добавляем scoped `AppErrorCode`
- Для TTS, STT и всех следующих шагов выпила legacy ошибок приоритет всегда на создание нового scoped `AppErrorCode`.
- Переиспользовать существующий код можно только при 100% точном совпадении по узкому use case, user-facing смыслу, summary и recovery.
- Если такого 100% совпадения нет, новый scoped `AppErrorCode` обязателен до миграции throw/catch paths.
- Broad cases считаются отдельными кодами для своих собственных сценариев и не являются “базовыми контейнерами” для соседних use cases.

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
- `AppError.from(...)` использовать только для внешних ошибок (`URLError`, `NSError`, framework/system/server-library errors). Наши domain/runtime errors туда передавать нельзя.
- Каждый новый call site `AppError.from(...)` требует отдельного согласования по конкретной ошибке и boundary. Использование `AppError.from(...)` “по умолчанию” запрещено.

### Что запрещено
- строить рабочую error-semantics на `NSError`/`URLError`/custom legacy errors глубже boundary;
- добавлять новые parallel error enums для app/runtime semantics;
- оставлять старые domain errors как “ещё один transport format” для UI.
- строить `underlying` вручную из наших own builders, строковых reason/message или helper-ов уровня app/runtime.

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

### Каскад source-first для текущего шага
| Каскад | Path | Текущий source of truth | Что должно происходить |
| --- | --- | --- | --- |
| 0 | `serverBacked` realtime transport / server-backed LLM | `ServerBackedWebSocketConnection`, `ServerBackedLlmCapability` уже строят `AppError` | Не трогать как источник новой миграции; downstream должен только сохранять готовый `AppError` |
| 1 | non-server-backed LLM provider boundaries (`ollama`, `openAICompatible`, `anthropic`, `apple`) | capability/factory throw sites уже в основном кидают `AppError`, но их нужно добить до точных code-ов без fallback в `unknown` | Идти в конкретные provider throw sites и заменять размытые `llmOperationFailed(...)` на scoped `AppErrorCode`, если recovery различается |
| 2 | TTS source paths | `TtsCapabilityFactory`, `AppleTtsCapability`, `TextToSpeechClient`, `CapabilitySessionRegistry.waitForTtsVoiceList` должны нести только `AppError` в source/runtime flows | Сначала добавить scoped `AppErrorCode` для TTS-specific user-facing semantics, затем перевести source throw/catch на `AppError` и убрать legacy error contracts из TTS runtime/session flows |
| 3 | STT source paths | `SttCapabilityFactory`, `WhisperSttCapability`, `CapabilitySessionRegistry.waitForSttModelSupport` всё ещё кидают `CapabilityError` | Сначала добавить scoped `AppErrorCode` для STT-specific user-facing semantics, затем перевести source throw/catch на `AppError` и убрать `CapabilityError` из STT runtime/session flows |
| 4 | Session registry orchestration | `CapabilitySessionRegistry` всё ещё адаптирует/теряет semantics, потому что источники выше не доведены | Трогать только после source-side миграции соответствующего path; registry не должен угадывать code за source layer |
| 5 | UI / feature classification | setup/chat/audio/history ещё местами живут на строках и побочных сигналах | Чистить только после того, как source и session state стабильно несут точный `AppError` |

### Приоритет 0. User-facing протечки
- [ ] Убрать все user-facing `String(describing: error)`/`localizedDescription` из chat/setup/audio/speech/history flows.
- [ ] Убедиться, что reducers/features передают в UI только `AppError` или derived `summary/recovery`.
- [ ] Убрать строковые эвристики, которые выбирают текст ошибки вместо typed `AppError`.

### Приоритет 1. Уже готовый source layer
- [x] Полностью выпилить `InferenceSessionsError` как отдельный runtime error type и перевести его источники/потребителей на `AppError`.
- [x] Разнести бывшие `InferenceSessionsError` semantics по правильным namespace: transport/server availability -> `network.*` / `realtime.*`, не оставляя эти кейсы в `inference.*`.
- [x] Полностью удалить `TransportError`: это internal legacy type, а не boundary input. Boundary ingest оставляем только для внешних transport/system errors, которые сразу превращаются в `AppError`.

### Приоритет 2. Non-server-backed source throw sites
- [x] Довести non-server-backed LLM provider throw sites до точных `AppErrorCode`, убирая generic `operationFailed` там, где recovery различается.

### План: развести каналы realtime / response / state перед следующими шагами
- [x] Закрепить `AppError` как единственный runtime contract для realtime transport: сериализация/десериализация живёт в `AppError`, `RealtimeErrorPayload` остаётся transport DTO без собственной semantic logic.
- [x] Закрепить `ConversationResponseFailedEvent` как terminal response-level event для конкретного `responseID`; не подменять его top-level realtime `error`.
- [x] Закрепить `conversation.updated` как единственный persisted state-sync канал для conversation error state: все локальные failure paths пишут `lastErrorMessage` + `lastAppErrorCode`.
- [x] Сузить top-level realtime `error` до request/protocol transport path: invalid inbound request, unsupported event, route-level failure до старта response stream, history/attachments/provider probe и похожие websocket request errors.
- [x] Убрать broad-broadcast top-level realtime `error` из `LocalMessageFacet` и `InferenceResponseLifecycleHandler`; эти пути должны ограничиваться `conversation.updated` и, для response stream path, `ConversationResponseFailedEvent`.
- [x] Для untyped incoming realtime payloads сохранить исходный server-supplied `message`; отсутствие `app_error_code` не должно ухудшать user-facing текст при rebroadcast/ingest.

- [x] Полностью выпилить `ProviderError` из TTS source/runtime paths: сначала добавить scoped `AppErrorCode` для TTS-specific failures, затем перевести `TtsCapabilityFactory`, `AppleTtsCapability`, `waitForTtsVoiceList`, TTS provisioning/runtime flows на `AppError`.
- [x] Полностью выпилить `CapabilityError` из STT source/runtime paths: не переиспользовать чужие broad cases для STT user-facing semantics; сначала добавить scoped `AppErrorCode` для STT-specific failures, затем перевести `SttCapabilityFactory`, `WhisperSttCapability`, `waitForSttModelSupport`, STT provisioning/runtime flows на `AppError`.

### Приоритет 3. Session / registry orchestration после source-side миграции
- [x] Полностью выпилить `CapabilitySessionRegistryError` из user-facing/runtime flows.
- [x] Полностью выпилить `RealtimeRoutesError` из app/runtime contract: не переиспользовать неточные broad cases; если текущие realtime/server/storage cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `RealtimeServerError` из app/runtime contract: не переиспользовать неточные broad cases; если текущие realtime/server cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.

### Прогресс: realtime error contracts
- [x] Добавить `request_id` в top-level realtime `error` и эхом возвращать его в request/response error paths.
- [x] Перевести `conversation.title.regenerate.failed` на top-level `error` с typed `AppError`.
- [x] Перевести `provider.tags.response.error` со строкового warning-канала на `RealtimeErrorPayload` и убрать `modelListError` side-channel.
- [x] Разделить `tool.execute.result` и `tool.execute.error`, оставив terminal failure вне mixed result payload.

### Приоритет 4. Conversation / facet families
- [x] Полностью выпилить `LocalMessageFacetError`.
- [ ] Полностью выпилить `LocalConversationsFacetError`: не переиспользовать неточные broad cases; если текущие storage/inference/realtime cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `ServerBackedMessageFacetError`: не переиспользовать неточные broad cases; если текущие realtime/inference/provider cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.

### Приоритет 5. History / attachment families
- [ ] Полностью выпилить `SyncError` / `HistorySyncError`: не переиспользовать неточные broad cases; если текущие storage/attachment cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `AttachmentUploadClientError`: не переиспользовать неточные broad cases; если текущие attachment/storage cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `AttachmentDownloadClientError`: не переиспользовать неточные broad cases; если текущие attachment/storage cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `AttachmentBinaryResolverError`: не переиспользовать неточные broad cases; если текущие attachment/storage cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `AttachmentPayloadEncodingError`: не переиспользовать неточные broad cases; если текущие attachment/storage cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.

### Приоритет 6. Setup / device-specific families
- [ ] Полностью выпилить `ServerBackedSetupError`: не переиспользовать неточные broad cases; если текущие realtime/server/auth/provider cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `RecordingPreparationError`: не переиспользовать неточные broad cases; если текущие auth/provider/attachment cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `AttachmentIngestError`: не переиспользовать неточные broad cases; если текущие attachment cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.
- [ ] Полностью выпилить `KeychainError` из user-facing/runtime contract: не переиспользовать неточные broad cases; если текущие auth/provider cases не совпадают по user-facing смыслу, сначала добавить scoped `AppErrorCode`.

### Приоритет 7. Cancellation cleanup
- [ ] Убедиться, что raw `CancellationError` нигде не используется как user-facing/runtime contract и всегда ingestится в `AppError` на boundary.

## Рабочий чеклист для каждого legacy error type
- [ ] Собрать все `throw LegacyError`.
- [ ] Собрать все `catch LegacyError`, `as? LegacyError`, `switch` по legacy cases.
- [ ] Собрать все места, где legacy error превращается в строку.
- [ ] Определить корректный `AppErrorCode` namespace для каждого case.
- [ ] Если namespace или существующий case недостаточно точный по user-facing смыслу, добавить scoped `AppErrorCode` case.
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

## Рабочий чеклист

### Pre-Edit Gate
- До любых правок выпиши таблицу по всем затронутым paths:
  - `path`
  - `источник ошибки`
  - `boundary ingest или domain mapping`
  - `target AppErrorCode / оставить message`
  - `что меняется в state/UI contract`
- Не начинай код, пока таблица не заполнена для всех paths шага.
- Любой новый helper допустим только если:
  - он обслуживает ровно один semantic class;
  - он не покрывает одновременно `serverBacked`, `http` и `onDevice`;
  - он не подменяет осмысленный `message` generic `.unknown`.
- Перед первым edit-ом явно проверь:
  - где `AppError` должен строиться в call site, а не через общий helper;
  - где `appError` должен остаться `nil`;
  - где teardown/reconnect может затереть `state.failure`.
- Любой новый `AppError.from(...)` call site перед кодом должен быть отдельно согласован:
  - какой внешний error ingest-ится;
  - почему это именно boundary;
  - какой `AppErrorCode` должен получиться;
  - почему это нельзя выразить точным domain builder-ом.
- Если второй review comment подряд ловит соседнюю регрессию в том же шаге:
  - остановить правки;
  - вернуться к path-by-path разбору;
  - не продолжать локальные фиксы поверх текущего diff.

### Перед правкой
- Выпиши отдельно все paths, которые затрагивает шаг: `serverBacked`, `http`, `onDevice`, local runtime, provider contract, transport boundary.
- Для каждого path зафиксируй:
  - какой user-facing signal был раньше;
  - какой `AppError` допустим;
  - где `appError` должен остаться `nil`, чтобы не перекрыть осмысленный `message`.
- Разрежь legacy family по domain-сценариям, а не по старым enum cases.

### Во время правки
- Не закрывай разные paths одним helper-ом только из-за одинаковой сигнатуры.
- Строй `AppError` только в call site, где известна реальная domain-ситуация.
- `AppError.from(...)` допустим только в real external boundary ingest. В provider/session/runtime code сначала определи domain-сценарий и создай точный `AppError` вручную.
- `serverBacked` path может выпускать `realtime.*`.
- Local/`http`/`onDevice` paths не должны выпускать `realtime.*`, если там нет transport boundary.
- Transport/connectivity semantics должны идти в `network.*` или `realtime.*`, а не в `provider.*` или `inference.*`.
- Если `AppError.from(...)` даёт только `.unknown`, не подменяй им более полезный `message`.
- Если recovery semantics различается, добавляй scoped `AppErrorCode`, а не впихивай сценарий в ближайший код.
- Не вводи новый parallel error channel. Используй существующий `SessionFailure` / `AppError`.
- Не создавай `underlying` вручную. `underlying` допустим только как результат ingest внешней ошибки на boundary.

### После правки
- Проверь, что `SessionFailure` не теряет `appError` на teardown/reconnect path.
- Проверь, что UI не деградирует с точного сообщения до generic `.unknown`.
- Проверь, что один и тот же `AppErrorCode` не начал означать разные сценарии.
- Перепиши тесты на явные domain-контракты, а не на новый generic helper.

### Red Flags
- Появился helper вида `from(error)`, `from(state)`, `sessionUnavailable(state?)`, который сам решает слишком много.
- Один helper внезапно обслуживает `serverBacked`, `http` и `onDevice` paths одновременно.
- Review comments идут серией “починили один кейс, сломали соседний”.
- Приходится спасать поведение строковым матчингом после supposedly typed-миграции.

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
