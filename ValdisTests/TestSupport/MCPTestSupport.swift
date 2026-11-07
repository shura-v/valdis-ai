import Foundation
import MCP

@testable import Valdis

/// Holds MCP inspections open until a test resolves them, oldest first per source.
actor MCPInspectionController {
    private struct StartWaiter {
        let requiredStarts: [String: Int]
        let continuation: CheckedContinuation<Void, Never>
    }

    private var continuations: [
        String: [CheckedContinuation<MCPToolSourceInspection, any Error>]
    ] = [:]
    private var startCounts: [String: Int] = [:]
    private var startWaiters: [StartWaiter] = []

    func inspect(
        _ descriptor: MCPToolSourceDescriptor
    ) async throws -> MCPToolSourceInspection {
        try await withCheckedThrowingContinuation { continuation in
            startCounts[descriptor.serverName, default: 0] += 1
            continuations[descriptor.serverName, default: []].append(continuation)
            resumeSatisfiedStartWaiters()
        }
    }

    func waitUntilStarted(_ serverNames: Set<String>) async {
        await waitUntilStarted(
            Dictionary(uniqueKeysWithValues: serverNames.map { ($0, 1) })
        )
    }

    /// Waits until each source has started at least the given number of inspections.
    func waitUntilStarted(_ requiredStarts: [String: Int]) async {
        guard isSatisfied(requiredStarts) == false else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(
                StartWaiter(
                    requiredStarts: requiredStarts,
                    continuation: continuation
                )
            )
        }
    }

    func resolve(
        serverName: String,
        result: Result<MCPToolSourceInspection, AppError>
    ) {
        guard var pending = continuations[serverName], pending.isEmpty == false else {
            return
        }
        let continuation = pending.removeFirst()
        continuations[serverName] = pending
        switch result {
        case let .success(inspection):
            continuation.resume(returning: inspection)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }

    private func resumeSatisfiedStartWaiters() {
        var pending: [StartWaiter] = []
        for waiter in startWaiters {
            if isSatisfied(waiter.requiredStarts) {
                waiter.continuation.resume()
            } else {
                pending.append(waiter)
            }
        }
        startWaiters = pending
    }

    private func isSatisfied(_ requiredStarts: [String: Int]) -> Bool {
        requiredStarts.allSatisfy { serverName, count in
            startCounts[serverName, default: 0] >= count
        }
    }
}

func makeMCPDescriptor(serverName: String) -> MCPToolSourceDescriptor {
    MCPToolSourceDescriptor(
        serverName: serverName,
        config: MCPRemoteServerConfig(
            url: URL(string: "https://\(serverName).example.com")!
        )
    )
}

func makeMCPConfigSnapshot(
    fileURL: URL,
    descriptors: [MCPToolSourceDescriptor]
) -> MCPConfigFileSnapshot {
    MCPConfigFileSnapshot(
        fileURL: fileURL,
        config: MCPConfig(
            servers: Dictionary(
                uniqueKeysWithValues: descriptors.map {
                    ($0.serverName, $0.config)
                }
            )
        )
    )
}

func makeMCPTool(name: String) -> Tool {
    Tool(name: name, description: nil, inputSchema: [:])
}
