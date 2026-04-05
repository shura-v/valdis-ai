# Code Style

This Markdown file is the canonical source of our style guidance. Keep `docs/codestyle.md` aligned only if automation requires it, but prefer editing this document first.

## Architecture guardrails

### Entity reuse (clarification)
- “Do not create new entities if you can reuse the old ones” means **avoid duplicating types or behaviors** (reducers, models, clients) when an existing construct can be extended. It is not a requirement to preserve legacy defaults, stored values, or backwards-compatible migrations—break schema/data when the task needs it, just don’t fork the architecture out of convenience.

### State machine ownership over event patching
- When a flow is modeled as a state machine, keep one explicit owner for lifecycle decisions. Events may confirm or terminate the current state, but they must not become a second source of truth that silently re-selects the active run/session.
- Do not fix review comments by adding ad hoc event-driven branches unless the branch strengthens the existing owner's invariant. If the fix causes an event stream to choose the active run, re-open a stopped lifecycle, or reinterpret stale callbacks after the fact, it is almost certainly the wrong layer.
- Before applying a lifecycle fix, write down the invariant in plain language:
  - who owns the transition;
  - which command selects the active run;
  - which events are only confirmations or terminal signals.
- Prefer boundary-level stale-event guards only at the edge of external asynchronous systems (for example, a transcriber runtime that may finish late). Do not spread those guards upward through reducers, sessions, and UI state just to satisfy one review comment.
- A good fix tightens ownership. A bad fix teaches another layer to "figure out" state from reordered events.

### Review comments on lifecycle code
- Treat review feedback as a possible invariant violation, not as a mandate to patch the nearest symptom.
- For every lifecycle-related comment, answer these questions before editing code:
  1. Which layer is the owner of this transition?
  2. Is the event proposing to change state, or only confirm state already chosen by the owner?
  3. Does the proposed fix add a new "if a late event arrives, reinterpret the lifecycle" branch?
- If the answer to (3) is yes, stop and look for a stricter owner-driven fix first.
- We optimize for a consistent state machine, not for quickly silencing the reviewer with local guards. A review fix that spreads ownership across multiple layers is a regression even if it makes the comment disappear.

## Language standards

### Swift 6 as the baseline
We target **Swift 6** across the entire codebase. This unlocks strict `Sendable` checking, actor isolation, and the rest of the modern concurrency safety model. Stick with Swift 6 language features and concurrency semantics when implementing new code so that we do not regress on compiler-enforced safety.

### Access control
- Avoid `public` and `open` modifiers in application code. Everything should default to internal access so refactors remain safe.
- If tests need to exercise internals, rely on `@testable import` instead of widening visibility.
- When you truly need an exported API (for example, in a future module or library), call it out explicitly in code review before adding an access modifier.

### Concurrency hygiene
- Never pass non-`Sendable` values across suspension points. Copy the minimal data you need into local `let` bindings before awaiting.
- Actor state may only store `Sendable` values (or `any Sendable`). Avoid `Any` storage inside actors.
- When storing callbacks inside actors, declare them as `@Sendable` (and `@MainActor` when they are UI-bound).
- Do not hold onto actor entries across `await`. Extract the data you need, remove/update the dictionary, then perform asynchronous work.
- Constrain generics to `Sendable` when downcasting from type-erased storage so casts remain safe.

### Async closure patterns
- Do **not** use optional `.map {}` to erase async callbacks. Create an explicit optional, assign a concrete closure, and keep the parameter typed as `any Sendable`.
- Prefer signatures such as `(@Sendable (any Sendable) async -> Void)?` (or `@MainActor @Sendable` variants) instead of manual `MainActor.run` hopping.
- If you ever must work with a non-`Sendable` type, copy the primitive values you need or mark it `@unchecked Sendable` with documented invariants—never shuttle the raw value across an `await`.

> **P.S.** Swift's type inference for async optionals is fragile. Avoid `onTeardown.map { ... }` or similar helpers when erasing closures; write the closure explicitly so the compiler stays happy.

### Async stream termination bags
- When an actor fans out the same `AsyncStream` events to multiple consumers, collect each subscriber's continuation in a lock-protected bag that can finish everything on teardown.
- The bag should live alongside (but outside) the actor so deallocation paths like `deinit` can call into it without violating actor isolation. Mark it `@unchecked Sendable` only after auditing that it never crosses suspension points and protects all shared state with a lock.
- Ensure every `finish` path drains the bag and respects prior error delivery: yield the failure once, then finish every continuation.
- Pair each `AsyncStream` continuation's `onTermination` with removal from the bag so cancelled subscribers do not leak.

`ServerBackedHistoryProvider` demonstrates the pattern via a `TerminationBag` helper that stores continuations by `UUID`, clears them under a mutex, and exposes `finishAllCompleted`/`finishAllFailed` helpers for the actor's termination paths.【F:Valdis/Core/v2/History/ServerBackedHistoryProvider.swift†L4-L82】【F:Valdis/Core/v2/History/ServerBackedHistoryProvider.swift†L120-L175】

### Swift concurrency fix workflow
- When applying small concurrency fixes, follow the **Swift Concurrency Fixer & Patch Bot** rules:
  1. Make only the smallest necessary edits; no refactors, renames, or new files.
  2. Output patches only (unified diff or exact replace blocks) when responding in that role.
  3. Ask for missing context instead of guessing when code fragments are unavailable.
  4. Treat warnings—especially concurrency diagnostics—as hard errors.
  5. Prefer explicit types whenever the compiler reports ambiguity.
- Use this checklist before submitting concurrency patches:
  - Do not attach `@Sendable` to parameter names; annotate the closure type instead.
  - When erasing teardown callbacks, target `@Sendable (any Sendable) async -> Void` and wrap casts explicitly.
  - Avoid naming variables `any`; prefer descriptive identifiers like `value`.
  - Specify generics or closure return types for `Task`, e.g. `Task<Success, Failure> { () async throws -> Success in … }`.
  - Remember `AsyncStream` has a single consumer—propagate cancellation by cancelling mapped tasks in `onTermination`.
  - Never rely on implicit conversions from non-`Sendable` values to `Sendable`; introduce adapters instead.
- Acceptance criteria for these fixes:
  - The project builds cleanly with `-warn-concurrency` enabled.
  - There are no “ambiguous without a type annotation” diagnostics.
  - There are no “Converting non-Sendable …” diagnostics.
  - There are no “‘@Sendable’ cannot be applied …” diagnostics.

### Platform minimums
Ship features against **macOS 26** and **iOS 26** (or newer). Anything deprecated prior to those releases must not appear in production code or documentation.

## Logging

We standardize on [`swift-log`](https://github.com/apple/swift-log) for all structured logging. This keeps observability consistent and fully testable.

### Rules
- Do not use `print` or `NSLog`. Always rely on `Logger` from the `Logging` framework.
- Initialize loggers with a descriptive label only, e.g. `let logger = Logger(label: "Module.Class")`.
- **Never include the literal product name (`"Valdis"`) in log labels or string constants.** The logger already prefixes messages with the bundle identifier, so repeating the name is redundant and noisy.
- Maintain a single logger per type (store it as an instance property or a static value when appropriate).
- Prefer structured metadata: `logger.info("msg", metadata: ["id": "\(id)"])`.
- Avoid hot-loop spam by throttling or sampling.

### Example
```swift
import Logging

final class SessionOrchestrator {
    private let logger = Logger(label: "SessionOrchestrator")

    func run(conversationId: UUID) async {
        logger.info("Run started", metadata: ["conversationId": "\(conversationId)"])
    }
}
```

## Data layer conventions

### Model policy
- **No optionals:** All stored properties must have concrete values.
- **Defaults required:** Provide a default for every stored property to satisfy SwiftData and CloudKit requirements.
- **Uniqueness attributes disallowed:** Avoid `@Attribute(.unique)` because of CloudKit conflicts.
- **Domain-qualified defaults:** Enum defaults must use fully-qualified syntax such as `Type.case`.
- **Approved defaults:**
  - `MessageRole.user`
  - `ConversationState.idle`
  - `Date()` (constructor functions are acceptable)
- **Sentinel values:**
  - `uuid_null`: `00000000-0000-0000-0000-000000000000`

SwiftData together with CloudKit requires fully-specified defaults for every stored field, the `Model` macro enforces domain-qualified enum defaults, and CloudKit cannot interoperate with uniqueness attributes. Follow these guardrails to keep migrations predictable.

### Rules
- Represent enum storage via raw values (`String` or `Int`).
- Never use enum types directly inside `#Predicate` definitions.
- Example pattern:
  - Model stores `stateRaw: String`.
  - Computed property `state: ConversationState` bridges to the raw storage.
- Within `#Predicate` and `FetchDescriptor`, reference only raw fields, e.g. `$0.stateRaw == ConversationStateCase.streaming.rawValue`.

## TCA conventions

We are standardizing on [The Composable Architecture (TCA)](https://github.com/pointfreeco/swift-composable-architecture) **version 1.23**. Please make sure any new reducers, stores, or views follow the conventions introduced in this release and its immediate predecessors:

- **Primary reference.** Use the [Swift Package Index documentation for TCA](https://swiftpackageindex.com/pointfreeco/swift-composable-architecture/main/documentation/composablearchitecture) as the canonical API guide. It reflects the latest behavior for observation, dependency management, and reducer composition on 1.23, and should inform the patterns you adopt in this codebase.
- In all reducers, when defining Scope, use the shorthand key path syntax (e.g. \.environment) instead of the explicit form (e.g. \State.environment or \Action.environment).
- **Use key-path scoping helpers.** Prefer `scope(state: \.child, action: \.child)` over deprecated case-path operators. This requires marking the action enum with `@CasePathable`.
- **Synthesize case accessors.** Apply `@dynamicMemberLookup` alongside `@CasePathable` (or model the domain with the `@Reducer` macro) so enum cases expose writable key paths that work with the new scoping APIs and `.case` extraction helpers.
- **Annotate reducers with `@Reducer`.** Stop conforming to `Reducer` manually. Wrap every domain in the macro (including helper reducers such as `ModeReducer`) and let it synthesize protocol requirements for you.
- **Drop `/Enum.case` syntax.** Always reach enum cases through dynamic member lookup, e.g. `scope(state: \.childCase, action: \.childCase)`, and annotate both state and action enums with `@CasePathable` so the compiler can synthesize writable case key paths.
- **Adopt `@ObservableState` in views.** Every feature state that drives SwiftUI must use `@ObservableState`, and SwiftUI views should keep their store as a stored property. Our macOS 26/iOS 26 minimums ship the native property wrapper, so do not reach for any perception backports. This replaces any use of `WithViewStore`—observe state directly on the store and send actions from there.
- **Resolve chat dependencies through clients.** Chat reducers must depend on `ChatClockClient`, `ConversationsClient`, `ConversationCommandsClient`, `MessagesClient`, `ChatSettingsClient`, and `ChatSelectionClient` instead of touching services, storage containers, or transport adapters directly. Live implementations already bridge to capability sessions so adopting these clients keeps side effects testable and aligned with the migration plan. 【F:Valdis/Core/v2/Conversations/ConversationCommandsClient.swift†L1-L78】【F:Valdis/Core/Dependencies/ChatSelectionClient.swift†L1-L47】
- **Avoid legacy perception wrappers.** `WithPerceptionTracking` (and the rest of the perception helpers) were deprecated before our minimums and are unavailable on our supported OSes. Access state directly on stores and derive bindings manually or via `Binding` helpers instead of wrapping content views. Do not import the `Perception` module in new code.
- **Scope optional children with SwiftUI control flow.** Replace `IfLetStore` with `if let` on the result of `store.scope(state:action:)`.
- **Render collections with `ForEach`.** Replace `ForEachStore` with SwiftUI's `ForEach`, optionally enumerating the scoped stores when you need positional data.
- **Lean on `@Presents` for presentation state.** `@PresentationState` is incompatible with `@ObservableState`. Switch to `@Presents` and drive sheets/alerts via SwiftUI's native modifiers (e.g. `sheet(item:)`, `alert(_:)`) using bindings derived from the store.
- **Do not use `WithViewStore`.** TCA 1.23 deprecated it in favor of observation via `@ObservableState`. Bind inputs with `Binding(get:set:)` and send actions from the store directly.
- **Drive enum state with vanilla `switch`/`case`.** `SwitchStore` and `CaseLet` are deprecated. Pattern-match on `store.state` (or a derived property), unwrap scoped stores with `store.scope(state: \\.child, action: \\.child)`, and provide fallbacks for `nil` scopes. This keeps us aligned with the observation tools introduced alongside `@ObservableState`.
- **See `CapabilitySetupView`** for a concrete pattern that scopes provider sub-stores via `store.scope(...)`, observes validity via Combine-backed helpers, and keeps SwiftUI bindings entirely perception-driven. In particular, `providerSetupSection` demonstrates the preferred way to `switch` on an enum-backed child state, unwrap scoped stores with optional binding, and render SwiftUI content without `SwitchStore` or other deprecated helpers.
- **Send actions from the main actor.** When performing async work that feeds actions back into the store, hop onto the main actor before calling `send(_:)` to avoid runtime warnings.
- **Do not annotate stores with `@MainActor`.** Keep `Store`, `StoreOf`, and any store-like wrappers actor-neutral; if you need a main-actor entry point, create a dedicated adapter that hops to the main actor before forwarding to the store.
- **Prepare view payloads on the main actor.** If you need to create initial state snapshots for `.task(id:)`, collect them on the main actor before sending them into the store.
- **Adopt modern SwiftUI change handlers.** Use the two-argument `.onChange(of:_:)` closure to access the new value directly instead of re-reading state.
- **Avoid unnecessary main-actor hops for read-only state.** You can safely read observable object properties such as IDs on the current actor when no mutation occurs.
- **Bridge settings through the store.** Views should observe `StoreOf<AppSettingsFeature>` directly, deriving bindings from state and sending actions for every mutation. Persisted values flow through the feature’s `DefaultsClient` dependency, keeping `UserDefaults` IO out of SwiftUI and preventing property-wrapper feedback loops. 【F:Valdis/Features/Setup/Steps/Server/ServerSetupView.swift†L19-L220】【F:Valdis/Features/RealtimeServer/RealtimeServerFeature.swift†L1-L200】【F:Valdis/Core/Dependencies/DefaultsClient.swift†L1-L116】

Document any additional migration findings here so we can prevent regressions in future TCA work.

### Test dependency overrides
- `IdGenerator` is wired with a deterministic `TestDependencyKey` default that always returns `00000000-0000-0000-0000-000000000001`. Override `dependencies.uuid` in tests that care about specific identifiers, but the shared default keeps host-app bootstrapping from touching the live implementation during test execution.

### TCA testing expectations
- **Avoid exhaustive expectations by default.** Treat `TestStore`'s exhaustive mode as an opt-in tool. Prefer verifying only the state mutations and effects that matter for the behavior under test so features stay decoupled from unrelated bookkeeping.
- **One behavior, one assertion cluster.** Split analytics tracking, navigation updates, and other side effects into focused tests. This eliminates "assertion roulette" and keeps failures actionable.
- **Prefer small tests over mega-scenarios.** When a reducer gains additional branches or effects, factor new tests instead of expanding an existing one. This prevents the "giant test" antipattern and keeps maintenance cost low.
- **Stabilize dependencies through targeted overrides.** Override only the clients each test needs. Broad dependency fixtures invite brittle failures whenever an implementation detail changes.
- **Guard against fragility.** If a reducer begins emitting new actions or mutations that are irrelevant to a scenario, your test should continue to pass. Use `.send`/`.receive` expectations sparingly and reach for helpers (e.g. `XCTAssertNoDifference`) to validate analytics payloads or similar side effects.
