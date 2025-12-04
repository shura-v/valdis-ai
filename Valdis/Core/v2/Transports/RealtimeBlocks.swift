import Foundation
import Logging

enum RealtimeBlockKind: Hashable, Sendable {
    case historySync
    case conversationList
    case messageCreate
}

actor RealtimeBlocksRegistry {
    private let logger: Logger
    private struct Block: Hashable, Sendable {
        var kind: RealtimeBlockKind
        var conversationID: UUID?
        var snapshotFingerprint: ProviderFingerprint
    }

    private struct ProviderFingerprint: Hashable, Sendable {
        var providerID: UUID
        var baseURL: String

        init(snapshot: ProviderSnapshot) {
            providerID = snapshot.id
            baseURL = Self.normalize(snapshot.baseURL)
        }

        private static func normalize(_ raw: String) -> String {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while value.hasSuffix("/") {
                value.removeLast()
            }
            return value
        }
    }

    private var blocks: Set<Block> = []
    private var currentSnapshot: ProviderSnapshot?

    init(logger: Logger = Logger(label: "Transports.RealtimeBlocksRegistry")) {
        self.logger = logger
    }

    func updateSnapshot(_ snapshot: ProviderSnapshot?) {
        guard snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        guard blocks.isEmpty == false else { return }
        blocks.removeAll()
        logger.warning(
            "realtime_blocks_cleared_on_snapshot_change",
            metadata: snapshotMetadata(snapshot)
        )
    }

    func recordDisconnectAfterSend(
        kind: RealtimeBlockKind,
        snapshot: ProviderSnapshot,
        conversationID: UUID?
    ) {
        if currentSnapshot == nil {
            currentSnapshot = snapshot
        } else if currentSnapshot != snapshot {
            return
        }
        let fingerprint = ProviderFingerprint(snapshot: snapshot)
        let block = Block(kind: kind, conversationID: conversationID, snapshotFingerprint: fingerprint)
        guard blocks.contains(block) == false else { return }
        blocks.insert(block)
        logger.warning(
            "realtime_block_recorded",
            metadata: metadata(kind: kind, snapshot: snapshot, conversationID: conversationID)
        )
    }

    func isBlocked(kind: RealtimeBlockKind, conversationID: UUID?) -> Bool {
        guard let snapshot = currentSnapshot else { return false }
        let fingerprint = ProviderFingerprint(snapshot: snapshot)
        return blocks.contains { block in
            guard block.kind == kind else { return false }
            guard block.snapshotFingerprint == fingerprint else { return false }
            return block.conversationID == conversationID
        }
    }
}

struct ServerBackedPendingBlockTracker: Sendable {
    struct PendingKind: Hashable {
        var kind: RealtimeBlockKind
        var conversationID: UUID?
    }

    private var pending: [RealtimeBlockKind: Set<UUID>] = [:]
    private var responseToRequest: [UUID: (UUID, UUID?)] = [:]
    private var conversationIDs: [RealtimeBlockKind: [UUID: UUID?]] = [:]

    mutating func trackSend(_ envelope: RealtimeEventEnvelope) {
        guard let info = PendingInfo(envelope) else { return }
        pending[info.kind, default: []].insert(info.requestID)
        conversationIDs[info.kind, default: [:]][info.requestID] = info.conversationID
        if let responseID = info.responseID {
            responseToRequest[responseID] = (info.requestID, info.conversationID)
        }
    }

    mutating func handleAcknowledgement(_ envelope: RealtimeEventEnvelope) {
        if clearHistoryResponse(envelope) { return }
        if clearConversationListResponse(envelope) { return }
        if clearMessageResponse(envelope) { return }
        _ = clearError(envelope)
    }

    mutating func consumePendingKinds() -> Set<PendingKind> {
        defer { reset() }
        return pendingKinds()
    }

    func pendingKinds() -> Set<PendingKind> {
        var result: Set<PendingKind> = []
        for (kind, ids) in pending where ids.isEmpty == false {
            for requestID in ids {
                let conversationID = conversationIDs[kind]?[requestID] ?? nil
                result.insert(PendingKind(kind: kind, conversationID: conversationID))
            }
        }
        return result
    }

    mutating func reset() {
        pending.removeAll()
        responseToRequest.removeAll()
        conversationIDs.removeAll()
    }
}

private extension ServerBackedPendingBlockTracker {
    struct PendingInfo {
        var kind: RealtimeBlockKind
        var requestID: UUID
        var responseID: UUID?
        var conversationID: UUID?

        init?(_ envelope: RealtimeEventEnvelope) {
            switch envelope.type {
            case .historySyncRequest:
                guard let request = envelope.decode(HistorySyncRequestEvent.self) else { return nil }
                self.kind = .historySync
                self.requestID = request.request_id
                self.responseID = nil
                self.conversationID = request.conversation_id
            case .conversationListRequest:
                guard let request = envelope.decode(ConversationListRequestEvent.self) else { return nil }
                self.kind = .conversationList
                self.requestID = request.request_id
                self.responseID = nil
                self.conversationID = nil
            case .conversationItemsCreate:
                guard let request = envelope.decode(ConversationItemsCreateEvent.self) else { return nil }
                self.kind = .messageCreate
                self.requestID = request.request_id
                self.responseID = request.create_response?.response_id
                self.conversationID = request.conversation_id
            default:
                return nil
            }
        }
    }

    mutating func clearHistoryResponse(_ envelope: RealtimeEventEnvelope) -> Bool {
        guard envelope.type == .historySyncResponse,
              let response = envelope.decode(HistorySyncResponseEvent.self) else {
            return false
        }
        guard response.has_more == false else { return true }
        let conversationID = conversationIDs[.historySync]?[response.request_id] ?? response.conversation_id
        clear(kind: .historySync, requestID: response.request_id, conversationID: conversationID)
        return true
    }

    mutating func clearConversationListResponse(_ envelope: RealtimeEventEnvelope) -> Bool {
        guard envelope.type == .conversationListResponse,
              let response = envelope.decode(ConversationListResponseEvent.self) else {
            return false
        }
        guard response.has_more == false else { return true }
        clear(kind: .conversationList, requestID: response.request_id, conversationID: nil)
        return true
    }

    mutating func clearMessageResponse(_ envelope: RealtimeEventEnvelope) -> Bool {
        let responseID: UUID?
        switch envelope.type {
        case .conversationResponseCreated:
            responseID = envelope.decode(ConversationResponseCreatedEvent.self)?.response_id
        case .conversationResponseCompleted:
            responseID = envelope.decode(ConversationResponseCompletedEvent.self)?.response_id
        case .conversationResponseFailed:
            responseID = envelope.decode(ConversationResponseFailedEvent.self)?.response_id
        case .conversationResponseCancelled:
            responseID = envelope.decode(ConversationResponseCancelledEvent.self)?.response_id
        default:
            responseID = nil
        }

        guard let responseID else { return false }
        guard let (requestID, conversationID) = responseToRequest.removeValue(forKey: responseID) else { return true }
        clear(kind: .messageCreate, requestID: requestID, conversationID: conversationID)
        return true
    }

    mutating func clearError(_ envelope: RealtimeEventEnvelope) -> Bool {
        guard envelope.type == .error,
              let payload = envelope.decode(ErrorEvent.self) else {
            return false
        }
        guard let requestString = payload.error.details["request_id"] ??
            payload.error.details["requestId"],
              let requestID = UUID(uuidString: requestString) else {
            return true
        }

        for (kind, ids) in pending {
            if ids.contains(requestID) {
                let conversationID = conversationIDs[kind]?[requestID] ?? nil
                clear(kind: kind, requestID: requestID, conversationID: conversationID)
                break
            }
        }
        return true
    }

    mutating func clear(kind: RealtimeBlockKind, requestID: UUID, conversationID: UUID?) {
        guard var ids = pending[kind] else { return }
        ids.remove(requestID)
        if ids.isEmpty {
            pending.removeValue(forKey: kind)
        } else {
            pending[kind] = ids
        }
        if let responseID = responseToRequest.first(where: { $0.value.0 == requestID })?.key {
            responseToRequest.removeValue(forKey: responseID)
        }
        conversationIDs[kind]?.removeValue(forKey: requestID)
        if conversationIDs[kind]?.isEmpty == true {
            conversationIDs.removeValue(forKey: kind)
        }
    }
}

private extension RealtimeBlocksRegistry {
    func metadata(
        kind: RealtimeBlockKind,
        snapshot: ProviderSnapshot,
        conversationID: UUID?
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "blockKind": .string(String(describing: kind)),
            "providerId": .string(snapshot.id.uuidString.lowercased())
        ]
        if snapshot.baseURL.isEmpty == false {
            metadata["baseURL"] = .string(snapshot.baseURL)
        }
        if let conversationID {
            metadata["conversationId"] = .string(conversationID.uuidString.lowercased())
        }
        return metadata
    }

    func snapshotMetadata(_ snapshot: ProviderSnapshot?) -> Logger.Metadata {
        guard let snapshot else { return [:] }
        var metadata: Logger.Metadata = [
            "providerId": .string(snapshot.id.uuidString.lowercased())
        ]
        if snapshot.baseURL.isEmpty == false {
            metadata["baseURL"] = .string(snapshot.baseURL)
        }
        return metadata
    }
}
