import Foundation

extension CapabilitySessionRegistry {
    func sessionForHistory(connectionId: UUID?) async -> HistorySession? {
        guard let llmSession = await sessionForLlm(connectionId: connectionId) else { return nil }
        let transport = await llmSession.transportConnection()
        let mode: HistorySession.Mode = transport == nil ? .noop : .sharedWithLlm
        return HistorySession(mode: mode, transport: transport)
    }
}

