import Foundation

protocol InferenceWorkflowManaging: Sendable {
    func submit(event: ProviderResponseCreateEvent) async
    func requiresConnection() async -> Bool
}

enum InferenceWorkflowTransport: Equatable {
    case realtime
    case local
}

actor InferenceWorkflowManager: InferenceWorkflowManaging {
    typealias DispatcherFactory = @Sendable () -> ProviderResponseDispatching

    private let settings: AppSettings
    private let realtimeFactory: DispatcherFactory
    private let localFactory: DispatcherFactory?
    private let onTransportChange: (@Sendable (InferenceWorkflowTransport) -> Void)?

    private var cachedRealtime: ProviderResponseDispatching?
    private var cachedLocal: ProviderResponseDispatching?
    private var lastResolvedTransport: InferenceWorkflowTransport?

    init(
        settings: AppSettings,
        realtimeFactory: @escaping DispatcherFactory,
        localFactory: DispatcherFactory?,
        onTransportChange: (@Sendable (InferenceWorkflowTransport) -> Void)? = nil
    ) {
        self.settings = settings
        self.realtimeFactory = realtimeFactory
        self.localFactory = localFactory
        self.onTransportChange = onTransportChange
    }

    func submit(event: ProviderResponseCreateEvent) async {
        let transport = await resolveTransport()
        let dispatcher = dispatcher(for: transport)

        if lastResolvedTransport != transport {
            lastResolvedTransport = transport
            if let onTransportChange {
                await MainActor.run {
                    onTransportChange(transport)
                }
            }
        }

        await dispatcher.submit(event: event)
    }

    func requiresConnection() async -> Bool {
        let transport = await resolveTransport()
        let dispatcher = dispatcher(for: transport)
        return dispatcher.requiresConnection
    }

    private func dispatcher(for transport: InferenceWorkflowTransport) -> ProviderResponseDispatching {
        switch transport {
        case .realtime:
            if let cachedRealtime {
                return cachedRealtime
            }
            let dispatcher = realtimeFactory()
            cachedRealtime = dispatcher
            return dispatcher
        case .local:
            if let cachedLocal {
                return cachedLocal
            }
            guard let localFactory else {
                // Fallback to realtime if local factory is unavailable.
                return dispatcher(for: .realtime)
            }
            let dispatcher = localFactory()
            cachedLocal = dispatcher
            return dispatcher
        }
    }

    private func resolveTransport() async -> InferenceWorkflowTransport {
        let wantsLocal = await MainActor.run { settings.isLocalRealtimeServerEnabled }
        if wantsLocal, localFactory != nil {
            return .local
        }
        return .realtime
    }
}
