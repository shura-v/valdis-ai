//
//  RealtimeAgent.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//
//  NOTE: This class is the TRANSPORT LAYER between AssistantService/UI and Vapor WebSocket server.
//  Responsibilities:
//   - Connect/disconnect WebSocket
//   - Encode outbound RealtimeEvent into JSON and send
//   - Decode inbound JSON into RealtimeEvent
//   - Surface events via simple callbacks (onEvent, onClose)



import Foundation
import os

@MainActor
final class RealtimeAgent: ObservableObject {
    private var task: URLSessionWebSocketTask?
    private let session = URLSession(configuration: .default)
    private var manualDisconnect = false
    private var reconnectAttempts = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var lastURL: URL?

    var onEvent: ((RealtimeEvent) -> Void)?
    var onClose: (() -> Void)?

    private let log = Logger(subsystem: "Valdis", category: "RealtimeAgent")

    private struct AckWaiter {
        let id: UUID
        let match: (RealtimeEvent) -> Bool
        let mapError: (RealtimeEvent) -> Error?
        let cont: CheckedContinuation<RealtimeEvent, Error>
    }
    private var ackWaiters: [UUID: AckWaiter] = [:]

    func send(event: RealtimeEvent) {
        guard let text = try? RealtimeEventCodec.encodeString(event) else { return }
        task?.send(.string(text)) { error in
            if let error = error {
                print("Send error: \(error)")
            }
        }
    }

    /// Socket.io-style emitWithAck: send a request event and await one matching response.
    /// - Parameters:
    ///   - request: outbound event to send
    ///   - timeout: seconds to wait before throwing timeout
    ///   - match: predicate to decide if an inbound event completes this request (success or error)
    ///   - mapError: if the inbound event represents an error, return an Error; otherwise return nil
    /// - Returns: the inbound event that satisfied `match` and did not map to an error
    func emitWithAck(request: RealtimeEvent,
                     timeout seconds: Double = 10,
                     match: @escaping (RealtimeEvent) -> Bool,
                     mapError: @escaping (RealtimeEvent) -> Error?) async throws -> RealtimeEvent {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RealtimeEvent, Error>) in
            let waiterId = UUID()
            // Register waiter *before* sending to avoid race with fast servers
            ackWaiters[waiterId] = AckWaiter(id: waiterId, match: match, mapError: mapError, cont: cont)

            // Send the request
            send(event: request)

            // Timeout
            let deadline = DispatchTime.now() + seconds
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                guard let self = self else { return }
                if let w = self.ackWaiters.removeValue(forKey: waiterId) {
                    w.cont.resume(throwing: NSError(domain: "RealtimeAgent", code: -1, userInfo: [NSLocalizedDescriptionKey: "emitWithAck timed out"]))
                }
            }
        }
    }

    private func normalizeWebSocketURL(_ url: URL) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let s = comps.scheme?.lowercased() {
            switch s {
            case "wss", "ws": break
            case "https": comps.scheme = "wss"
            case "http":  comps.scheme = "ws"
            default: return nil
            }
        } else { return nil }
        if comps.path.isEmpty || comps.path == "/" {
            comps.path = "/api/v1/realtime"
        }
        return comps.url
    }

    private func scheduleReconnect(url: URL) {
        reconnectWorkItem?.cancel()
        reconnectAttempts += 1
        let delay = min(Double(reconnectAttempts) * 2.0, 30.0) // exponential backoff, max 30s
        let work = DispatchWorkItem { [weak self] in
            self?.connect(url: url)
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        log.info("Scheduled reconnect in \\(delay, privacy: .public)s")
    }

    private func listen() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    print("WS receive error: \(error)")
                    self.task?.cancel()
                    self.onClose?()
                    if let url = self.lastURL, self.manualDisconnect == false {
                        self.scheduleReconnect(url: url)
                    }
                case .success(let message):
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8),
                           let event = try? RealtimeEventCodec.decode(data) {
                            // First, try to satisfy a pending emitWithAck waiter
                            if !self.ackWaiters.isEmpty {
                                for (key, w) in self.ackWaiters { // copy-safe iteration
                                    if w.match(event) {
                                        self.ackWaiters.removeValue(forKey: key)
                                        if let err = w.mapError(event) {
                                            w.cont.resume(throwing: err)
                                        } else {
                                            w.cont.resume(returning: event)
                                        }
                                        self.listen()
                                        return
                                    }
                                }
                            }
                            // Otherwise, forward to general callback
                            self.onEvent?(event)
                        }
                    case .data(let data):
                        if let event = try? RealtimeEventCodec.decode(data) {
                            // First, try to satisfy a pending emitWithAck waiter
                            if !self.ackWaiters.isEmpty {
                                for (key, w) in self.ackWaiters { // copy-safe iteration
                                    if w.match(event) {
                                        self.ackWaiters.removeValue(forKey: key)
                                        if let err = w.mapError(event) {
                                            w.cont.resume(throwing: err)
                                        } else {
                                            w.cont.resume(returning: event)
                                        }
                                        self.listen()
                                        return
                                    }
                                }
                            }
                            // Otherwise, forward to general callback
                            self.onEvent?(event)
                        }
                    @unknown default:
                        break
                    }
                    self.listen()
                }
            }
        }
    }

    func connect(url: URL) {
        manualDisconnect = false
        reconnectAttempts = 0
        guard let wsURL = normalizeWebSocketURL(url) else {
            print("RealtimeAgent: invalid URL (expected ws/wss/http/https): \(url)")
            onClose?()
            return
        }
        lastURL = wsURL
        task = session.webSocketTask(with: wsURL)
        task?.resume()
        listen()
    }

    func disconnect() {
        manualDisconnect = true
        task?.cancel(with: .goingAway, reason: nil)
        onClose?()
        if !ackWaiters.isEmpty {
            let waiters = ackWaiters
            ackWaiters.removeAll()
            let err = NSError(domain: "RealtimeAgent", code: -2, userInfo: [NSLocalizedDescriptionKey: "WebSocket disconnected"])
            waiters.values.forEach { $0.cont.resume(throwing: err) }
        }
    }
}
