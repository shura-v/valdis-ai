import Foundation
import Logging

actor ClientToolsSessionCoordinator {
    private let capabilitySessions: CapabilitySessionsClient
    private let defaults: DefaultsClient
    private let logger: Logger
    private var observationTasks: [Task<Void, Never>] = []

    init(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        logger: Logger = Logger(label: "ClientToolsSessionCoordinator")
    ) {
        self.capabilitySessions = capabilitySessions
        self.defaults = defaults
        self.logger = logger
    }

    func start() {
        guard observationTasks.isEmpty else { return }
        observationTasks = [
            Task { await observeSessionState() },
            Task { await observeUseTools() },
            Task { await observeEnabledLocalTools() },
            Task { await observeUseServerTools() }
        ]
    }

    func stop() {
        let tasks = observationTasks
        observationTasks.removeAll()
        tasks.forEach { $0.cancel() }
    }

    private func observeSessionState() async {
        let states = capabilitySessions.observe(.llm)
        for await state in states {
            guard Task.isCancelled == false else { break }
            guard state.provider?.kind == .serverBacked, state.phase == .connected else { continue }
            await sendCurrentSnapshot(reason: "session_connected")
        }
    }

    private func observeUseTools() async {
        let values = defaults.observeBool(.useTools)
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "use_tools_changed")
        }
    }

    private func observeEnabledLocalTools() async {
        let values = defaults.observeStringArray(.enabledLocalTools)
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "enabled_local_tools_changed")
        }
    }

    private func observeUseServerTools() async {
        let values = defaults.observeBool(.useServerTools)
        for await _ in values {
            guard Task.isCancelled == false else { break }
            await sendCurrentSnapshot(reason: "use_server_tools_changed")
        }
    }

    private func sendCurrentSnapshot(reason: String) async {
        guard let sessionState = await capabilitySessions.current(.llm),
              sessionState.provider?.kind == .serverBacked,
              sessionState.phase == .connected
        else {
            return
        }

        do {
            let useTools = defaults.getBool(.useTools) ?? true
            let enabledLocalTools = defaults.getStringArray(.enabledLocalTools) ?? []
            let useServerTools = defaults.getBool(.useServerTools) ?? false
            let tools = useTools ? ToolDefinitionCatalog.snapshot(enabledToolIDs: enabledLocalTools) : []

            try await capabilitySessions.withLlmSession { session, state in
                guard state.provider?.kind == .serverBacked, state.phase == .connected else { return }
                guard let transport = await session.transportConnection() else { return }

                let event = ClientToolsUpdatedEvent(
                    tools_enabled: useTools,
                    use_server_tools: useServerTools,
                    tools: tools
                )
                let envelope = try RealtimeEventEnvelope(event)
                let command = TransportCommand(
                    id: UUID(),
                    payload: .realtime(envelope)
                )
                try await transport.send(command)
                logger.info(
                    "client_tools_snapshot_sent",
                    metadata: [
                        "reason": .string(reason),
                        "toolCount": .stringConvertible(tools.count),
                        "enabledToolCount": .stringConvertible(tools.filter(\.enabled).count),
                        "toolsEnabled": .stringConvertible(useTools),
                        "useServerTools": .stringConvertible(useServerTools)
                    ]
                )
            }
        } catch {
            logger.warning(
                "client_tools_snapshot_send_failed",
                metadata: [
                    "reason": .string(reason),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
