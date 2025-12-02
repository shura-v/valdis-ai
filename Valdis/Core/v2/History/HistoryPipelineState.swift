import Foundation

struct HistoryConversationPipelineState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case waitingForSession
        case syncing
        case blocked
        case failed(HistorySyncError)
    }

    var phase: Phase
    var hasCompletedInitialSync: Bool
    var sessionPhase: SessionPhase
    var hasActiveSession: Bool

    static let initial = Self(
        phase: .idle,
        hasCompletedInitialSync: false,
        sessionPhase: .idle,
        hasActiveSession: false
    )
}
