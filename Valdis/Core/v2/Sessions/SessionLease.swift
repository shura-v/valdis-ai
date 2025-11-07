import Foundation

struct SessionLeaseToken: Sendable, Equatable, Hashable {
    let capability: Capability
    let connectionId: UUID?
    let leaseId: UUID

    init(capability: Capability, connectionId: UUID?, leaseId: UUID = UUID()) {
        self.capability = capability
        self.connectionId = connectionId
        self.leaseId = leaseId
    }
}

struct SessionLease<Session: Sendable>: Sendable {
    let session: Session
    let state: SessionState
    let token: SessionLeaseToken

    init(session: Session, state: SessionState, token: SessionLeaseToken) {
        self.session = session
        self.state = state
        self.token = token
    }
}
