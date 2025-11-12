import Foundation

extension CapabilitySessionRegistry {
    func sessionForHistory() async -> HistorySession? {
        guard let llmSession = await sessionForLlm() else { return nil }
        let transport = await llmSession.transportConnection()
        let mode: HistorySession.Mode = transport == nil ? .noop : .sharedWithLlm
        return HistorySession(mode: mode, transport: transport)
    }
}
