import Foundation
import Logging

struct RealtimeBlockContext: Equatable, Sendable {
    var payloadBytes: Int?
    var payloadLimitBytes: Int?
    var closeCode: Int?
    var closeReason: String?
    var errorDescription: String?

    init(
        payloadBytes: Int? = nil,
        payloadLimitBytes: Int? = nil,
        closeCode: Int? = nil,
        closeReason: String? = nil,
        errorDescription: String? = nil
    ) {
        self.payloadBytes = payloadBytes
        self.payloadLimitBytes = payloadLimitBytes
        self.closeCode = closeCode
        self.closeReason = closeReason
        self.errorDescription = errorDescription
    }
}

struct RealtimeBlock: Equatable, Sendable {
    var kind: RealtimeBlockKind
    var conversationID: UUID?
    var providerID: UUID
    var baseURL: String
    var payloadBytes: Int?
    var payloadLimitBytes: Int?
    var closeCode: Int?
    var closeReason: String?
    var errorDescription: String?
}

enum RealtimeBlockKind: Hashable, Sendable {
    case historySync
    case conversationList
    case messageCreate
}

actor RealtimeBlocksRegistry {
    private let logger: Logger
    private struct BlockKey: Hashable, Sendable {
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

    private var blocks: [BlockKey: RealtimeBlock] = [:]
    private var lastBlock: RealtimeBlock?
    private var currentSnapshot: ProviderSnapshot?
    private var blockHandler: (@Sendable (RealtimeBlock) async -> Void)?

    init(logger: Logger = Logger(label: "Transports.RealtimeBlocksRegistry")) {
        self.logger = logger
    }

    func updateSnapshot(_ snapshot: ProviderSnapshot?) {
        guard snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        guard blocks.isEmpty == false || lastBlock != nil else { return }
        blocks.removeAll()
        lastBlock = nil
        logger.warning(
            "realtime_blocks_cleared_on_snapshot_change",
            metadata: snapshotMetadata(snapshot)
        )
    }

    func recordDisconnectAfterSend(
        kind: RealtimeBlockKind,
        snapshot: ProviderSnapshot,
        conversationID: UUID?,
        context: RealtimeBlockContext = RealtimeBlockContext()
    ) {
        if currentSnapshot == nil {
            currentSnapshot = snapshot
        } else if currentSnapshot != snapshot {
            return
        }
        let fingerprint = ProviderFingerprint(snapshot: snapshot)
        let key = BlockKey(kind: kind, conversationID: conversationID, snapshotFingerprint: fingerprint)
        let block = RealtimeBlock(
            kind: kind,
            conversationID: conversationID,
            providerID: snapshot.id,
            baseURL: snapshot.baseURL,
            payloadBytes: context.payloadBytes,
            payloadLimitBytes: context.payloadLimitBytes ?? snapshot.realtimePayloadLimitBytes,
            closeCode: context.closeCode,
            closeReason: normalizedReason(context.closeReason),
            errorDescription: context.errorDescription
        )
        let isNew = blocks.updateValue(block, forKey: key) == nil
        lastBlock = block
        guard isNew else { return }
        logger.warning(
            "realtime_block_recorded",
            metadata: metadata(kind: kind, snapshot: snapshot, conversationID: conversationID, block: block)
        )
        let handler = blockHandler
        if let handler {
            Task { await handler(block) }
        }
    }

    func isBlocked(kind: RealtimeBlockKind, conversationID: UUID?) -> Bool {
        guard let snapshot = currentSnapshot else { return false }
        let fingerprint = ProviderFingerprint(snapshot: snapshot)
        let key = BlockKey(kind: kind, conversationID: conversationID, snapshotFingerprint: fingerprint)
        return blocks[key] != nil
    }

    func takeLastBlock() -> RealtimeBlock? {
        defer { lastBlock = nil }
        return lastBlock
    }

    func setBlockHandler(_ handler: (@Sendable (RealtimeBlock) async -> Void)?) {
        blockHandler = handler
    }

    func currentProviderSnapshot() -> ProviderSnapshot? {
        currentSnapshot
    }
}

struct ServerBackedPendingBlockTracker: Sendable {
    struct PendingKind: Hashable {
        var kind: RealtimeBlockKind
        var conversationID: UUID?
        var payloadBytes: Int?
        var payloadLimitBytes: Int?

        init(
            kind: RealtimeBlockKind,
            conversationID: UUID?,
            payloadBytes: Int? = nil,
            payloadLimitBytes: Int? = nil
        ) {
            self.kind = kind
            self.conversationID = conversationID
            self.payloadBytes = payloadBytes
            self.payloadLimitBytes = payloadLimitBytes
        }
    }

    private var pending: [RealtimeBlockKind: Set<UUID>] = [:]
    private var responseToRequest: [UUID: (UUID, UUID?)] = [:]
    private var conversationIDs: [RealtimeBlockKind: [UUID: UUID?]] = [:]
    private var payloadBytes: [RealtimeBlockKind: [UUID: Int]] = [:]
    private var payloadLimitBytes: [RealtimeBlockKind: [UUID: Int]] = [:]

    mutating func trackSend(
        _ envelope: RealtimeEventEnvelope,
        payloadBytes: Int? = nil,
        payloadLimitBytes: Int? = nil
    ) {
        guard let info = PendingInfo(envelope) else { return }
        pending[info.kind, default: []].insert(info.requestID)
        conversationIDs[info.kind, default: [:]][info.requestID] = info.conversationID
        if let responseID = info.responseID {
            responseToRequest[responseID] = (info.requestID, info.conversationID)
        }
        if let payloadBytes {
            self.payloadBytes[info.kind, default: [:]][info.requestID] = payloadBytes
        }
        let limit = info.payloadLimitBytes ?? payloadLimitBytes
        if let limit {
            self.payloadLimitBytes[info.kind, default: [:]][info.requestID] = limit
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
        var aggregated: [PendingKind: PendingKind] = [:]
        for (kind, ids) in pending where ids.isEmpty == false {
            for requestID in ids {
                let conversationID = conversationIDs[kind]?[requestID] ?? nil
                let key = PendingKind(kind: kind, conversationID: conversationID)
                let payloadBytes = payloadBytes[kind]?[requestID]
                let payloadLimitBytes = payloadLimitBytes[kind]?[requestID]
                var existing = aggregated[key] ?? key
                if let payloadBytes {
                    if let current = existing.payloadBytes {
                        existing.payloadBytes = max(current, payloadBytes)
                    } else {
                        existing.payloadBytes = payloadBytes
                    }
                }
                if existing.payloadLimitBytes == nil {
                    existing.payloadLimitBytes = payloadLimitBytes
                }
                aggregated[key] = existing
            }
        }
        return Set(aggregated.values)
    }

    mutating func reset() {
        pending.removeAll()
        responseToRequest.removeAll()
        conversationIDs.removeAll()
        payloadBytes.removeAll()
        payloadLimitBytes.removeAll()
    }
}

private extension ServerBackedPendingBlockTracker {
    struct PendingInfo {
        var kind: RealtimeBlockKind
        var requestID: UUID
        var responseID: UUID?
        var conversationID: UUID?
        var payloadLimitBytes: Int?

        init?(_ envelope: RealtimeEventEnvelope) {
            switch envelope.type {
            case .historySyncRequest:
                guard let request = envelope.decode(HistorySyncRequestEvent.self) else { return nil }
                self.kind = .historySync
                self.requestID = request.request_id
                self.responseID = nil
                self.conversationID = request.conversation_id
                self.payloadLimitBytes = request.payload_limit_bytes > 0 ? request.payload_limit_bytes : nil
            case .conversationListRequest:
                guard let request = envelope.decode(ConversationListRequestEvent.self) else { return nil }
                self.kind = .conversationList
                self.requestID = request.request_id
                self.responseID = nil
                self.conversationID = nil
                self.payloadLimitBytes = request.payload_limit_bytes > 0 ? request.payload_limit_bytes : nil
            case .conversationItemsCreate:
                guard let request = envelope.decode(ConversationItemsCreateEvent.self) else { return nil }
                self.kind = .messageCreate
                self.requestID = request.request_id
                self.responseID = request.create_response?.response_id
                self.conversationID = request.conversation_id
                self.payloadLimitBytes = nil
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
        payloadBytes[kind]?.removeValue(forKey: requestID)
        if payloadBytes[kind]?.isEmpty == true {
            payloadBytes.removeValue(forKey: kind)
        }
        payloadLimitBytes[kind]?.removeValue(forKey: requestID)
        if payloadLimitBytes[kind]?.isEmpty == true {
            payloadLimitBytes.removeValue(forKey: kind)
        }
    }
}

private extension RealtimeBlocksRegistry {
    func metadata(
        kind: RealtimeBlockKind,
        snapshot: ProviderSnapshot,
        conversationID: UUID?,
        block: RealtimeBlock? = nil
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
        if let payloadBytes = block?.payloadBytes {
            metadata["payloadBytes"] = .stringConvertible(payloadBytes)
        }
        if let payloadLimitBytes = block?.payloadLimitBytes {
            metadata["payloadLimitBytes"] = .stringConvertible(payloadLimitBytes)
        }
        if let closeCode = block?.closeCode {
            metadata["closeCode"] = .stringConvertible(closeCode)
        }
        if let closeReason = block?.closeReason, closeReason.isEmpty == false {
            metadata["closeReason"] = .string(closeReason)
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

    func normalizedReason(_ reason: String?) -> String? {
        guard let normalized = reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              normalized.isEmpty == false else {
            return nil
        }
        return normalized
    }
}
