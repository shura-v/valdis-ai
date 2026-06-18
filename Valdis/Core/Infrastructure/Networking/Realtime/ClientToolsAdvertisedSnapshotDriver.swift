import Foundation

struct ClientToolsAdvertisedSnapshot: Sendable, Equatable {
    let toolsEnabled: Bool
    let useServerTools: Bool
    let tools: [ToolDefinitionDTO]

    var enabledToolNames: Set<String> {
        Set(
            tools
                .filter(\.enabled)
                .map(\.name)
        )
    }
}

enum ClientToolsAdvertisedSnapshotEvent: Sendable, Equatable {
    case clear
    case snapshot(ClientToolsAdvertisedSnapshot)
}

struct ClientToolsAdvertisedSnapshotDriver: Sendable {
    var events: @Sendable () -> AsyncStream<ClientToolsAdvertisedSnapshotEvent>
}

extension ClientToolsAdvertisedSnapshotDriver {
    static func live(
        capabilitySessions: CapabilitySessionsClient,
        defaults: DefaultsClient,
        toolCatalog: ClientToolCatalogClient
    ) -> Self {
        Self(
            events: {
                AsyncStream { continuation in
                    func currentSnapshot() async -> ClientToolsAdvertisedSnapshot? {
                        guard let sessionState = await capabilitySessions.current(.llm),
                              sessionState.provider?.kind == .serverBacked,
                              sessionState.phase == .connected
                        else {
                            return nil
                        }

                        let useTools = defaults.getBool(.useTools) ?? true
                        let enabledLocalTools = defaults.getStringArray(.enabledLocalTools) ?? []
                        let useServerTools = defaults.getBool(.useServerTools) ?? false
                        let webSearchEnabled = defaults.getBool(.webSearchEnabled) ?? false
                        let tools = useTools
                            ? await toolCatalog.snapshot(enabledLocalTools, webSearchEnabled)
                            : []

                        return ClientToolsAdvertisedSnapshot(
                            toolsEnabled: useTools,
                            useServerTools: useServerTools,
                            tools: tools
                        )
                    }

                    let tasks = [
                        Task<Void, Never> {
                            let states = capabilitySessions.observe(.llm)
                            for await state in states {
                                guard Task.isCancelled == false else { break }
                                if state.provider?.kind == .serverBacked, state.phase == .connected {
                                    if let snapshot = await currentSnapshot() {
                                        continuation.yield(.snapshot(snapshot))
                                    }
                                } else {
                                    continuation.yield(.clear)
                                }
                            }
                        },
                        Task<Void, Never> {
                            let values = defaults.observeBool(.useTools)
                            for await _ in values {
                                guard Task.isCancelled == false else { break }
                                if let snapshot = await currentSnapshot() {
                                    continuation.yield(.snapshot(snapshot))
                                }
                            }
                        },
                        Task<Void, Never> {
                            let values = defaults.observeStringArray(.enabledLocalTools)
                            for await _ in values {
                                guard Task.isCancelled == false else { break }
                                if let snapshot = await currentSnapshot() {
                                    continuation.yield(.snapshot(snapshot))
                                }
                            }
                        },
                        Task<Void, Never> {
                            let values = defaults.observeBool(.useServerTools)
                            for await _ in values {
                                guard Task.isCancelled == false else { break }
                                if let snapshot = await currentSnapshot() {
                                    continuation.yield(.snapshot(snapshot))
                                }
                            }
                        },
                        Task<Void, Never> {
                            let values = defaults.observeBool(.webSearchEnabled)
                            for await _ in values {
                                guard Task.isCancelled == false else { break }
                                if let snapshot = await currentSnapshot() {
                                    continuation.yield(.snapshot(snapshot))
                                }
                            }
                        },
                        Task<Void, Never> {
                            let values = toolCatalog.observeChanges()
                            for await _ in values {
                                guard Task.isCancelled == false else { break }
                                if let snapshot = await currentSnapshot() {
                                    continuation.yield(.snapshot(snapshot))
                                }
                            }
                        }
                    ]

                    continuation.onTermination = { _ in
                        tasks.forEach { $0.cancel() }
                    }
                }
            }
        )
    }
}
