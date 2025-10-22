import ComposableArchitecture
import Foundation

protocol InferenceWorkflowManaging: Sendable {
    func submit(event: ProviderResponseCreateEvent) async
    func requiresConnection() async -> Bool
    func session(for transport: InferenceWorkflowTransport) async -> ChatWorkflowProviderSession
    func preferredTransport() async -> InferenceWorkflowTransport
}

enum InferenceWorkflowTransport: Equatable {
    case realtime
    case local
}

actor InferenceWorkflowManager: InferenceWorkflowManaging {
    typealias DispatcherFactory = @Sendable () -> ProviderResponseDispatching

    private let settingsStore: StoreOf<AppSettingsFeature>
    private let realtimeFactory: DispatcherFactory
    private let localFactory: DispatcherFactory?
    private let onTransportChange: (@Sendable (InferenceWorkflowTransport) -> Void)?

    private var cachedRealtime: ProviderResponseDispatching?
    private var cachedLocal: ProviderResponseDispatching?
    private var lastResolvedTransport: InferenceWorkflowTransport?

    init(
        settingsStore: StoreOf<AppSettingsFeature>,
        realtimeFactory: @escaping DispatcherFactory,
        localFactory: DispatcherFactory?,
        onTransportChange: (@Sendable (InferenceWorkflowTransport) -> Void)? = nil
    ) {
        self.settingsStore = settingsStore
        self.realtimeFactory = realtimeFactory
        self.localFactory = localFactory
        self.onTransportChange = onTransportChange
    }

    func submit(event: ProviderResponseCreateEvent) async {
        let requestedTransport = await resolveTransport()
        let (resolvedTransport, dispatcher) = dispatcher(for: requestedTransport)

        if lastResolvedTransport != resolvedTransport {
            lastResolvedTransport = resolvedTransport
            if let onTransportChange {
                await MainActor.run {
                    onTransportChange(resolvedTransport)
                }
            }
        }

        await dispatcher.submit(event: event)
    }

    func requiresConnection() async -> Bool {
        let transport = await resolveTransport()
        let (_, dispatcher) = dispatcher(for: transport)
        return dispatcher.requiresConnection
    }

    func preferredTransport() async -> InferenceWorkflowTransport {
        await resolveTransport()
    }

    func session(for transport: InferenceWorkflowTransport) async -> ChatWorkflowProviderSession {
        let (resolvedTransport, dispatcher) = dispatcher(for: transport)
        return ChatWorkflowProviderSession(
            transport: resolvedTransport,
            requiresConnection: dispatcher.requiresConnection,
            submit: { event in
                await dispatcher.submit(event: event)
            }
        )
    }

    private func dispatcher(for transport: InferenceWorkflowTransport) -> (InferenceWorkflowTransport, ProviderResponseDispatching) {
        switch transport {
        case .realtime:
            if let cachedRealtime {
                return (.realtime, cachedRealtime)
            }
            let dispatcher = realtimeFactory()
            cachedRealtime = dispatcher
            return (.realtime, dispatcher)
        case .local:
            if let cachedLocal {
                return (.local, cachedLocal)
            }
            guard let localFactory else {
                // Fallback to realtime if local factory is unavailable.
                return dispatcher(for: .realtime)
            }
            let dispatcher = localFactory()
            cachedLocal = dispatcher
            return (.local, dispatcher)
        }
    }

    private func resolveTransport() async -> InferenceWorkflowTransport {
        let wantsLocal = await MainActor.run {
            settingsStore.withState(\.isLocalRealtimeServerEnabled)
        }
        if wantsLocal, localFactory != nil {
            return .local
        }
        return .realtime
    }
}
