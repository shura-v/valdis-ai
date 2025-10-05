//
//  RealtimeEventCodec.swift
//  Valdis
//
//  Thin, strongly-typed codec for WS events.
//  NOTE: This file defines the CODEC LAYER for realtime events.
//  Compatible with Vapor 4.117 WebSocket handlers.
//

import Foundation

enum RealtimeEventCodec {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func decode(_ data: Data) throws -> RealtimeEvent {
        let envelope = try decoder.decode(EventEnvelope.self, from: data)
        switch envelope.type {
        case .error: return try ErrorEvent.fromJSON(data)
        case .responseCreate: return try ResponseCreateEvent.fromJSON(data)
        case .responseCancel: return try ResponseCancelEvent.fromJSON(data)
        case .sessionUpdate: return try SessionUpdateEvent.fromJSON(data)
        case .responseCreated: return try ResponseCreatedEvent.fromJSON(data)
        case .responseOutputTextDelta: return try OutputTextDeltaEvent.fromJSON(data)
        case .responseCompleted: return try ResponseCompletedEvent.fromJSON(data)
        case .setupProviderProbeRequest: return try SetupProviderProbeRequestEvent.fromJSON(data)
        case .setupProviderProbeResult: return try SetupProviderProbeResultEvent.fromJSON(data)
        case .responseError: return try ResponseErrorEvent.fromJSON(data)
        case .modelsListRequest: return try ModelsListRequestEvent.fromJSON(data)
        case .modelsListResult: return try ModelsListResultEvent.fromJSON(data)
        }
    }

    static func encode(_ event: RealtimeEvent) throws -> Data {
        // 1) кодируем само событие
        let payload = try event.toJSON()
        // 2) превращаем в словарь и добавляем type
        guard var obj = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            throw NSError(
                domain: "RealtimeEventCodec",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Invalid payload"]
            )
        }
        obj["type"] = type(of: event).eventType.rawValue
        // 3) обратно в Data
        return try JSONSerialization.data(withJSONObject: obj, options: [])
    }

    static func encodeString(_ event: RealtimeEvent) throws -> String {
        let data = try encode(event)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

private struct EventEnvelope: Decodable {
    let type: RealtimeEventType
}
