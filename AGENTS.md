# AGENTS (Role-based, condensed)

> This file is for agents. It condenses our style guide. The canonical source remains `docs/codestyle.md`. Terminology (server-backed/host runtime, single-writer storage, etc.) lives in `docs/glossary.md`; skim it when in doubt.

---

## Global (applies to all agents)
- **Prefer simpler solutions.** If the user suggests a complex approach, look for a simpler, more elegant variant and propose it. Avoid speculative "for the future" abstractions.
- **Prefer architecturally correct fixes over quick local patches.** Do not choose the fastest fix if it duplicates behavior, bypasses existing abstractions, or hides the real integration point; implement the smallest change that still preserves the intended architecture.
- **Production compatibility.** The app is in production; preserve backward compatibility and avoid breaking changes without explicit migration or approval.
- **No gold-plating.** Every edit must serve the current task directly. Do not introduce extra layers “just in case”; unnecessary patterns slow us down and hide bugs.
- **No implicit caches.** Never add caching or reuse short-circuits (skipping work because “we already have data”) unless the user explicitly asks for it; prefer re-running the flow even if it costs extra work.
- Never pull legacy APIs or temporary adapters into new architecture work; build against the target entities and mark legacy touchpoints for removal.
- Do NOT create new entities if you can reuse the old ones (i.e., avoid duplicating models/reducers/behaviors when an existing type can be extended; this is not a mandate to preserve stored values or “legacy” defaults).
- **Client-first bias.** Optimize for the single end-user experience, even if it increases work on the local “server” process. Do not add extra guardrails or dedup layers “just in case” when the upstream contract already guarantees correctness; redundancy that hurts UX is forbidden.
- **No business fallbacks without approval.** Never add silent/automatic fallbacks (auto-substitutions, default choices, or “best effort” overrides) for user-facing business data. If input is invalid or missing, surface an explicit error/warning. Any fallback requires explicit user approval.
- **AppError policy.** Use `AppError` as the only app/runtime error contract. Prefer `summary` + `recovery` in primary UI. An explicitly labeled details/help view may additionally show the diagnostic information needed for troubleshooting. Do not surface `NSError.localizedDescription` directly outside that detailed diagnostic context.
- **AppError codes.** Use nested cases (`.realtime(.handshakeBadResponse)`, `.network(.timedOut)`, etc.). If a code is too broad, add a more specific nested case instead of introducing a parallel error type.
- **No synthetic NSError.** Do not create `NSError` in app code as a working error model, and do not justify it as an “interop boundary”. If the scenario matters to our logic, add a scoped `AppErrorCode` case and throw/build `AppError` directly.
- **System error ingestion.** Raw framework/system errors may exist only as input from external APIs and must be converted to `AppError` at the nearest boundary. Keep them out of primary UI; include the necessary underlying information in an explicit diagnostic details/help view when it helps troubleshooting.
- Если добавляешь новую сущность — предпочитай новый файл вместо наращивания огромных, чтобы не терять контекст и не усложнять правки.
- **Swift 6 baseline.** Enforce strict `Sendable`, actor isolation, modern concurrency.
- **Интеграция SDK.** Строить интеграцию на документированных публичных API закреплённой версии. Сохранять согласованное поведение продукта; прежнее устройство Valdis само по себе не требует совместимости. Если штатный API не выражает продуктовое требование, показать конкретное расхождение и согласовать решение до реализации обхода или изменения требования.
- **Dependency integrity.** Полный запрет на патчи сторонних библиотек: не изменять их source/manifests в SwiftPM checkout или cache, не применять сохранённые патчи/build hooks и не подменять dependency модифицированным fork/vendor copy. Использовать неизменённый upstream; несовместимость сначала разбирать на границе интеграции, не исправлять правкой библиотеки.
- **Patch etiquette.** Make the smallest diff; no refactors/renames/new files unless requested. Treat warnings as errors (`-warn-concurrency` clean). Prefer explicit types when the compiler reports ambiguity.
- **Review stale code.** During review, look for APIs, fields, reducers, or helpers that are no longer referenced after the change. Call them out explicitly in the review comment (e.g. "this looks unused now — can we remove it or mark it deprecated?"). Prefer removal over keeping dead code.
- **Access control.** Default to internal. Avoid `public`/`open`. Use `@testable import` in tests. Discuss exported APIs in review before widening visibility.
- **Platforms.** Target **macOS 15** / **iOS 18** or newer. Do not use APIs deprecated before these.
- **Tests.** Follow `docs/tests.md` for Swift 6 testing rules (concurrency, TCA clients, event streams, and checklists).
- **Test dependencies.** Сторонние зависимости подключать только к основному target `Valdis`. `ValdisTests` использует зависимости host-приложения через `Allow Testing Host Application APIs`; не добавлять в тестовый target package/product dependencies и отдельную линковку сторонних frameworks/libraries. Прямой `import` стороннего модуля в тестовом Swift-файле не является основанием для добавления зависимости в target.
- **Tests/builds.** Агент может самостоятельно запускать и повторять тесты в рамках текущей задачи: после правок — затронутые тесты, для приёмки этапа — согласованный набор. Отдельное подтверждение на каждый прогон не требуется. Это разрешение включает сборку для тестов; отдельные сборки — по просьбе пользователя.
- **Acceptance (global).** Build is clean; follows rules below; conforms to sections by role.
- **Changelog.** Обновляй `docs/CHANGELOG.md` только после завершения задачи (задача = md-файл в `docs/tasks`) или если я явно попрошу; формат прежний: дата/время, заголовок, короткое описание, новые записи сверху.
- Когда делаешь таску с чекбоксами и я говорю "commit", это значит что таска прошла ревью и её можно пометить как выполненную
- При реализации каждого чекбокса сразу отмечай его выполненным в задаче.
- **Tests.** Запускать тесты только через `xcodebuild test` или `make test`, который вызывает `xcodebuild test`.
- **Tests.** При запуске тестов через агента задавать таймаут минимум 60 секунд.
- **Tests.** Запускать `xcodebuild` вне песочницы: не тратить ход на sandbox-прогон, потому что для этого repo он стабильно упирается в Xcode/SwiftPM caches и permissions.

---

## Role: Concurrency Guard
**Hygiene**
- Never pass non-`Sendable` across `await`. Copy only needed values into local `let` bindings.
- Actor state stores only `Sendable` / `any Sendable`. Avoid `Any` in actors.
- Callbacks stored in actors must be `@Sendable` (and `@MainActor` for UI).
- Do not hold actor entries across suspension; extract/update first, then `await`.
- Constrain generics to `Sendable` when downcasting from type-erased storage.

**Async closures & streams**
- Do **not** use optional `.map {}` to erase async callbacks. Use explicit optional of type `(@Sendable (any Sendable) async -> Void)?` and wrap casts clearly.
- Apply `@Sendable` to the **closure type or literal**, not parameter identifiers.
- For `Task`, specify generics/return type: `Task<Success, Failure> { () async throws -> Success in … }`.
- `AsyncStream` has a single consumer; when mapping, cancel the mapping task in `continuation.onTermination`.

**Fix workflow (small patches)**
1. Smallest necessary edits only.
2. Output patches (diffs) when operating in fixer mode.
3. Ask for missing context instead of guessing.
4. Treat concurrency warnings as hard errors.
5. Prefer explicit types when ambiguity appears.

**Acceptance (concurrency)**
- No “ambiguous without a type annotation” diagnostics.
- No “Converting non-Sendable …” diagnostics.
- No “‘@Sendable’ cannot be applied …” diagnostics.

---

## Role: Logging Guard
- Use [`swift-log`](https://github.com/apple/swift-log) exclusively; no `print`/`NSLog`.
- One logger per type, init with a descriptive label: `Logger(label: "Module.Class")`.
- **Do not include the literal product name `"Valdis"`** in labels/strings (bundle already prefixes).
- Prefer structured metadata: `logger.info("msg", metadata: ["id": "\(id)"])`.
- Avoid hot-loop spam; throttle/sample.

*Example*
```swift
import Logging
final class SessionOrchestrator {
  private let logger = Logger(label: "SessionOrchestrator")
  func run(conversationId: UUID) async {
    logger.info("Run started", metadata: ["conversationId": "\(conversationId)"])
  }
}
```

---

## Role: Data Model Guard
**Model policy**
- **No optionals** in stored properties; every field has a default.
- Provide defaults compatible with SwiftData & CloudKit.
- Avoid `@Attribute(.unique)` (conflicts in CloudKit).
- Enum defaults are domain-qualified (`Type.case`).
- Approved defaults include: `MessageRole.user`, `ConversationState.idle`, `Date()`.
- Sentinel: `uuid_null = 00000000-0000-0000-0000-000000000000`.

**Rules**
- Store enums as raw values (`String`/`Int`).
- Never use enum types directly in `#Predicate`.
- Pattern: store `stateRaw`, compute `state`.
- In `#Predicate`/`FetchDescriptor`, reference raw fields only (e.g., `$0.stateRaw == ConversationStateCase.streaming.rawValue`).

---

## Role: TCA Guard (v1.23)
**Core**
- Annotate reducers with `@Reducer`; stop conforming to `Reducer` manually.
- View-driving state uses `@ObservableState`; views keep stores as stored properties.
- Scope via `store.scope(state: \.child, action: \.child)` and key-path helpers (`@CasePathable` + `@dynamicMemberLookup` as needed). Drop `/Enum.case` syntax.

**Forbidden / Deprecated**
- No `WithViewStore`, `SwitchStore`, `CaseLet`, `IfLetStore`, `ForEachStore`.
- No perception wrappers/backports; do not import `Perception` (unavailable on our OS minimums).

**SwiftUI integration**
- Optional children: use native SwiftUI control flow (`if let` on scoped stores).
- Collections: use `ForEach` (optionally enumerating scoped stores).
- Presentation: use `@Presents` with native SwiftUI (`sheet(item:)`, `alert(_:)`).

**Threading & updates**
- Send actions on the **main actor**.
- Do **not** annotate `Store`/`StoreOf` with `@MainActor`; wrap the store in a main-actor adapter when you need that isolation.
- Prepare initial view payloads on the main actor before `.task(id:)`.
- Use modern `.onChange(of:_:)` (two-argument) to access the new value directly.
- Avoid unnecessary main-actor hops for read-only access.

**Chat dependencies (must)**
- Resolve chat reducers through clients, not services/agents directly:
  `ChatClockClient`, `ConversationsClient`, `ConversationCommandsClient`, `MessagesClient`, `ChatSettingsClient`, `ChatSelectionClient`.  
  Live implementations bridge capability sessions to keep side effects testable.  
  See: `Valdis/Core/v2/Conversations/ConversationCommandsClient.swift`, `ChatSelectionClient.swift`.

**Reference pattern**
- See `CapabilitySetupView` for preferred scoping, validation, and SwiftUI bindings.

---

## Role: Platform & Deprecations
- Ship only against **macOS 15 / iOS 18** or newer.
- Do not introduce APIs deprecated before those targets.

---

## Notes
- Document additional migration findings here to prevent regressions.
- Local note: I can reference `/Users/super/git/WhisperKit` for implementation details; if access is missing, I will ask for it.
- The Valdis website lives in a separate sibling repository at `../valdis-site`; use that repo for website code and publishing work, not `docs/posts.md` in this app repo.
- Current work targets the in-flight MVP only; assume a closed system with no legacy clients or phased deployments. Plan migrations accordingly (no mixed-client rollout phase).
- **Incremental guardrail:** перед началом миграции проговаривай с пользователем границы шага. Не выполняй широкие рефакторинги “по цепочке”, если чеклист требует поэтапного включения. Сначала зафиксируй минимальный инкремент (scope, затрагиваемые подпункты), затем действуй в его рамках и синхронизируй дальнейшие шаги отдельно.
- **Code review etiquette:** после ревью обсуждай замечания, прежде чем вносить правки. Не начинай фиксы “с места в карьер” — сначала уточни намерение (особенно если поведение могло быть ожидаемым) и жди явного “поправь” от пользователя.
- **Commit policy:** не создавай коммиты по собственной инициативе. Держи изменения в рабочем дереве, пока пользователь явно не попросит “коммитим”. Перед коммитом обязательно обнови changelog и актуальные чекбоксы в задаче.
- **Release meaning:** когда пользователь просит “сделать релиз”, это означает: взять все новые записи из `docs/CHANGELOG.md`, определить текущую версию из проекта, и добавить в `docs/whats-new.md` только пользовательские изменения (без внутренней/технической информации).
- **Commit messages:** использовать Conventional Commits (например, `feat: ...`, `fix: ...`, `chore: ...`).
- **Large blast-radius edits:** если изменение требует массового обновления тестов/контрактов или затрагивает общие зависимости, обязательно обсуди подход с пользователем до начала работ.
- For full detail and rationale, see `docs/codestyle.md`.
- Audience context: single-user deployment where realtime bridges a client app to the Mac-hosted LLM; prioritize this remote-control workflow in tradeoffs. “Server-backed” maps to a client/server split, where the client can be iOS or macOS depending on the runtime setup.
- Trusted client assumption: in this single-user realtime setup, the connected `client` is treated as trusted because it is the same end-user who owns and controls the `server`/host runtime. Do not reason about the realtime client as an arbitrary third-party tenant unless a task explicitly changes that trust model.
- `ServerBackedMessageFacet` в UI — это просто клиентский адаптер, который шлёт запросы серверу по websocket; всё выполнение (inference, history, rename) происходит на Mac (`RealtimeRoutes` + локальные фасеты).
- Loopback guard: когда на Mac запущен realtime сервер, локальный UI не может выбрать server-backed провайдера (и наоборот) — избегаем самоподключения, идущее вразрез с контрактом “iPhone → Mac”.
- **Session lifecycle invariant:** после `disconnecting(A) → disconnected(A)` мы полностью уничтожаем A, затем идём `connecting(B) → connected(B)`. Никогда не вводите `connectionId` (ни во внешних API, ни во внутренних структурах) — в каждый момент времени существует только одна сессия на capability. `SessionState.phase` — единственный источник правды.
- **Realtime-only clientId:** единственный идентификатор сокета — `clientId`, который выдаёт `RealtimeRoutes.registerConnection` и хранит `ClientHub`/`SocketStore`. Он используется только для регистрации/отписки и точечных логов внутри `RealtimeRoutes`. Никакой clientId/connectionId не должен попадать в фасеты, клиентов или registry, и не участвует в cancel/promote/handshake логике.
- **User-facing terminology:** в пользовательском UI/release copy использовать термины `client`/`server`; не использовать внутренний термин `server-backed` и не привязывать формулировки к устройствам (`Mac`/`iPhone`), если это не критично для шага. Не подразумевать, что `client` = только `iOS`: клиентом может быть и `macOS`.
- UI copy ships in English only; no localized strings.
- No `fatalError`/`preconditionFailure` in app code — surface controlled errors instead so the UI can handle them.
- Никогда не выполняй `git checkout --` или аналогичные команды отката файлов без прямой просьбы пользователя — такие действия приводят к потере оплаченного времени и усилий.
