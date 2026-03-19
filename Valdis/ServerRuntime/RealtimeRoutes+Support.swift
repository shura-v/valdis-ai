import Foundation
import Vapor

extension RealtimeRoutes {
    func currentServerPassword() -> String? {
        try? SecretRepo.shared.get(for: serverPasswordRef)
    }

    func bearerToken(from request: Request) -> String? {
        if let bearer = request.headers.bearerAuthorization?.token,
           let normalized = HTTPAuth.normalizeBearer(bearer) {
            return normalized
        }
        if let raw = request.headers.first(name: .authorization),
           let normalized = HTTPAuth.normalizeBearer(raw) {
            return normalized
        }
        return nil
    }

    func timingSafeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var result: UInt8 = 0
        for idx in left.indices {
            result |= left[idx] ^ right[idx]
        }
        return result == 0
    }

    internal func emitError(
        _ appError: AppError,
        ws: WebSocket?,
        clientId: UUID?,
        conversationId: UUID? = nil,
        requestId: String? = nil,
        fallbackDetails: [String: String] = [:]
    ) async {
        if let ws {
            await eventEmitter.sendError(
                appError: appError,
                ws: ws,
                conversationId: conversationId,
                requestId: requestId,
                fallbackDetails: fallbackDetails
            )
            return
        }

        if let clientId,
           let socket = await socketStore.socket(for: clientId)
        {
            await eventEmitter.sendError(
                appError: appError,
                ws: socket,
                conversationId: conversationId,
                requestId: requestId,
                fallbackDetails: fallbackDetails
            )
            return
        }

        await eventEmitter.sendError(
            appError: appError,
            ws: nil,
            conversationId: conversationId,
            requestId: requestId,
            fallbackDetails: fallbackDetails
        )
    }

    internal func handleUnsupportedInboundEvent(
        eventType: RealtimeEventType,
        ws: WebSocket?,
        clientId: UUID?,
        requestId: String? = nil
    ) async {
        let appError = AppError(code: .realtime(.unsupportedEvent))
        await emitError(
            appError,
            ws: ws,
            clientId: clientId,
            requestId: requestId,
            fallbackDetails: [
                "app_error_code": appError.code.stableCode,
                "event_type": eventType.rawValue
            ]
        )
    }

    internal func handleUnknownInboundEventType(
        _ rawType: String,
        ws: WebSocket?,
        clientId: UUID?,
        requestId: String? = nil
    ) async {
        let appError = AppError(code: .realtime(.unsupportedEvent))
        await emitError(
            appError,
            ws: ws,
            clientId: clientId,
            requestId: requestId,
            fallbackDetails: [
                "app_error_code": appError.code.stableCode,
                "event_type": rawType
            ]
        )
    }

    internal func unknownInboundEventType(from data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let typeRaw = object["type"] as? String,
            RealtimeEventType(rawValue: typeRaw) == nil
        else {
            return nil
        }

        return typeRaw
    }

    internal func requestIDString(from data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let payload = object["payload"] as? [String: Any],
            let requestID = payload["request_id"]
        else {
            return nil
        }

        if let string = requestID as? String {
            let normalized = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return normalized.isEmpty ? nil : normalized
        }
        return nil
    }

    internal func requestIDString(from event: any RealtimeEvent) -> String? {
        let mirror = Mirror(reflecting: event)
        for child in mirror.children {
            guard child.label == "request_id" else { continue }
            if let value = child.value as? UUID {
                return value.uuidString
            }
            if let value = child.value as? String {
                let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return normalized.isEmpty ? nil : normalized
            }
        }
        return nil
    }

    internal func payloadSizeBytes<E: RealtimeEvent>(_ event: E) -> Int? {
        do {
            return try encodedEnvelopeSize(event)
        } catch {
            logger.error(
                "Failed to measure realtime payload size",
                metadata: [
                    "event": .string(type(of: event).eventType.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
    }

    internal func encodedEnvelopeSize<E: RealtimeEvent>(_ event: E) throws -> Int {
        let envelope = try RealtimeEventEnvelope(event)
        let payloadObject = try JSONSerialization.jsonObject(with: envelope.payload)
        let wrapped: [String: Any] = [
            "type": envelope.type.rawValue,
            "payload": payloadObject
        ]
        let encoded = try JSONSerialization.data(withJSONObject: wrapped)
        return encoded.count
    }

    internal func emitConversationToolsSkip(
        _ event: ConversationToolsSkipEvent,
        clientIDs: [UUID]
    ) async {
        for clientID in clientIDs {
            guard let socket = await socketStore.socket(for: clientID) else {
                continue
            }
            do {
                try await socket.emit(
                    event,
                    logger: logger,
                    metadata: [
                        "clientId": .string(clientID.uuidString),
                        "conversationId": .string(event.conversation_id.uuidString),
                        "responseId": .string(event.response_id?.uuidString ?? "")
                    ]
                )
            } catch {
                logger.warning(
                    "Failed to emit conversation tools skip",
                    metadata: [
                        "clientId": .string(clientID.uuidString),
                        "conversationId": .string(event.conversation_id.uuidString),
                        "responseId": .string(event.response_id?.uuidString ?? ""),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }
}
