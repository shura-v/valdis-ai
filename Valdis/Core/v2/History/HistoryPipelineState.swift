import Foundation

struct HistoryConversationPipelineState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case waitingForSession
        case syncing
        case failed(HistorySyncError)
    }

    var phase: Phase
    var hasCompletedInitialSync: Bool
    var pendingReplayCount: Int
    var sessionPhase: SessionPhase
    var hasActiveSession: Bool

    static let initial = Self(
        phase: .idle,
        hasCompletedInitialSync: false,
        pendingReplayCount: 0,
        sessionPhase: .idle,
        hasActiveSession: false
    )
}
