import Foundation
import Vapor

/// Stores active WebSocket connections keyed by connection identifiers.
actor SocketStore {
    private var sockets: [UUID: WebSocket] = [:]

    func set(_ socket: WebSocket, for id: UUID) {
        sockets[id] = socket
    }

    func remove(id: UUID) {
        sockets.removeValue(forKey: id)
    }

    func socket(for id: UUID) -> WebSocket? {
        sockets[id]
    }

    func allSockets() -> [UUID: WebSocket] {
        sockets
    }
}
