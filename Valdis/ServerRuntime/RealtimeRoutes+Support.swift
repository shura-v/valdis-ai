import Foundation
import Vapor

extension RealtimeRoutes {
    internal func emitDeprecatedEventError(
        eventType: RealtimeEventType,
        clientId: UUID,
        conversationId: UUID?
    ) async {
        let appName = AppEnvironment.shared.appName
        await emitError(
            "This event is no longer supported by the server. Update \(appName) on current device.",
            ws: nil,
            clientId: clientId,
            conversationId: conversationId,
            details: [
                "type": eventType.rawValue,
                "error_kind": "deprecated_event"
            ]
        )
    }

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
        _ message: String,
        ws: WebSocket?,
        clientId: UUID?,
        conversationId: UUID? = nil,
        details: [String: String]
    ) async {
        if let ws {
            await eventEmitter.sendError(
                msg: message,
                ws: ws,
                conversationId: conversationId,
                details: details
            )
            return
        }

        if let clientId,
           let socket = await socketStore.socket(for: clientId)
        {
            await eventEmitter.sendError(
                msg: message,
                ws: socket,
                conversationId: conversationId,
                details: details
            )
            return
        }

        await eventEmitter.sendError(
            msg: message,
            ws: nil,
            conversationId: conversationId,
            details: details
        )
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
}
