# CapabilitySessionsClient — canonical contract
**Status:** Authoritative. Все последующие задачи по сессиям должны ссылаться на этот документ и подтверждать соответствие API.

## Overview
Единственный `CapabilitySessionsClient` обслуживает все capability (LLM / STT / TTS). Дополнительные «подклиенты» запрещены: любые фичи и слои используют только этот контракт. Документ фиксирует окончательную архитектуру чтения `SessionState` и регистрации awaitable disconnect-хуков.

## Disconnect flow (optimistic)
- CapabilitySessionStateRegistry получает событие смены провайдера/selection для capability.
- It updates the OLD connection entry to `phase = .disconnecting` and publishes it first — this already prevents the UI from jumping back to `idle`.
- Then it creates a new connection entry for that capability (new `connectionId`) with `phase = .connecting` and publishes it, so the UI sees a smooth `disconnecting → connecting` transition without intermediate `idle`.
- In parallel, it takes the OLD connection entry, reads its registered before-disconnect hooks, and **awaits all of them** (each hook is `async -> Void`).
- Only **after** all hooks for the old `connectionId` are awaited, the registry performs the physical teardown/close for that old connection.
- Because hooks are bound to `(capability, connectionId)`, they do not leak to the new connection; the new connection should register its own hooks if needed.
- For uncontrolled / remote / network-driven disconnects (socket closed by server, network lost, timeout), the registry MUST NOT await hooks: it simply clears all hooks for that (capability, connectionId) and publishes the failure/idle state. Awaitable hooks are executed only for controlled (our) disconnects.

```swift    
import Foundation

enum Capability: Sendable {
    case llm
    case stt
    case tts
}

struct SessionState: Equatable, Sendable {
    var capability: Capability
    var connectionId: UUID?
    var provider: ProviderSnapshot?
    var phase: SessionPhase
    var failure: SessionFailure?
}

enum SessionPhase: Sendable {
    case idle
    case connecting
    case connected
    case disconnecting
    case failed
}

struct SessionFailure: Sendable {
    var reason: String?
    var message: String?
    var occurredAt: Date
}

struct CapabilitySessionsClient: Sendable {
    // 1. read current state for single capability
    var current: @Sendable (_ capability: Capability) async -> SessionState?
    // 2. subscribe to updates for single capability
    var observe: @Sendable (_ capability: Capability) -> AsyncStream<SessionState>
    // 3. infra access to live sessions (глобальный клиент; других быть не должно)
    var withLlmSession: @Sendable (_ body: @Sendable (any LlmSession) async -> Void) async
    var withSttSession: @Sendable (_ body: @Sendable (any SttSession) async -> Void) async
    var withTtsSession: @Sendable (_ body: @Sendable (any TtsSession) async -> Void) async
    // 4. register / remove before-disconnect hooks (per capability + connectionId)
    var addBeforeDisconnectHook: @Sendable (_ capability: Capability, _ action: @Sendable @escaping () async -> Void) async -> DisconnectHookToken?
    var removeBeforeDisconnectHook: @Sendable (_ token: DisconnectHookToken) async -> Void
}
```

```swift
struct DisconnectHookToken: Sendable, Equatable {
    let capability: Capability
    let connectionId: UUID
    let hookId: UUID
}

/// Per-feature storage for multiple hooks.
struct DisconnectHookBag: Sendable {
    private var storage: [Capability: [DisconnectHookToken]] = [:]

    mutating func insert(_ token: DisconnectHookToken) {
        storage[token.capability, default: []].append(token)
    }

    mutating func remove(_ token: DisconnectHookToken) {
        guard var tokens = storage[token.capability] else { return }
        tokens.removeAll { $0 == token }
        storage[token.capability] = tokens
    }

    mutating func takeAll(for capability: Capability) -> [DisconnectHookToken] {
        defer { storage[capability] = [] }
        return storage[capability] ?? []
    }

    mutating func removeAll() {
        storage.removeAll()
    }
}
```

## Usage in a feature (example)
```swift
@Dependency(\.legacyCapabilitySessions) var sessions

struct LlmSetupFeature {
    struct State: Equatable {
        var llmState: SessionState?
        var disconnectHooks = DisconnectHookBag()
        var activeRequestId: UUID?
    }

    enum Action {
        case onAppear
        case onDisappear
        case llmUpdated(SessionState)
        case startInference(String)
        case inferenceFinished(UUID)
    }

    func reduce(into state: inout State, action: Action) async {
        switch action {
        case .onAppear:
            if let current = await sessions.current(.llm) {
                state.llmState = current
            }
            // subscribe for future updates
            Task {
                for await next in sessions.observe(.llm) {
                    await send(.llmUpdated(next))
                }
            }
            // register infra cancel hook (general one)
            if let token = await sessions.addBeforeDisconnectHook(.llm, {
                await sessions.withLlmSession { session in
                    // await session.cancelAll()
                }
            }) {
                state.disconnectHooks.insert(token)
            }

        case .onDisappear:
            for token in state.disconnectHooks.takeAll(for: .llm) {
                await sessions.removeBeforeDisconnectHook(token)
            }

        case let .startInference(text):
            let requestId = UUID()
            state.activeRequestId = requestId

            // hook specifically for THIS inference
            if let token = await sessions.addBeforeDisconnectHook(.llm, {
                await sessions.withLlmSession { session in
                    // await session.cancel(requestId: requestId)
                }
            }) {
                state.disconnectHooks.insert(token)
            }

            // actually start inference on the live LLM session
            await sessions.withLlmSession { session in
                // await session.infer(text: text, requestId: requestId)
            }

        case let .inferenceFinished(id):
            // in real code we would match token to requestId; here we detach all LLM hooks
            for token in state.disconnectHooks.takeAll(for: .llm) {
                await sessions.removeBeforeDisconnectHook(token)
            }

        case let .llmUpdated(newState):
            state.llmState = newState
        }
    }
}
```
