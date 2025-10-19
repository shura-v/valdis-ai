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
//   - Surface events via AsyncStream publishers for higher-level services

import Combine
import Foundation
import Network
import Logging

@MainActor
final class RealtimeAgent: NSObject, ObservableObject {
    enum ConnectionState {
        case disconnected
        case connecting
        case connected
    }

    @Published private(set) var connectionState: ConnectionState = .disconnected
    private var task: URLSessionWebSocketTask?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        return URLSession(configuration: configuration, delegate: self, delegateQueue: OperationQueue.main)
    }()
    private var manualDisconnect = false
    private var reconnectAttempts = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var lastURL: URL?
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "RealtimeAgent.pathMonitor")
    private var lastPathSignature: String?
    private var hasSeenInitialPathUpdate = false
    private var lastForegroundReconnectAt: Date?

    private var eventContinuations: [UUID: AsyncStream<RealtimeEvent>.Continuation] = [:]
    private var openContinuations: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var closeContinuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    private let log = Logger(label: "RealtimeAgent")
    let historySyncEnabled: Bool

    private struct AckWaiter {
        let id: UUID
        let match: (RealtimeEvent) -> Bool
        let mapError: (RealtimeEvent) -> Error?
        let cont: CheckedContinuation<RealtimeEvent, Error>
    }
    private var ackWaiters: [UUID: AckWaiter] = [:]

    init(historySyncEnabled: Bool = false) {
        self.historySyncEnabled = historySyncEnabled
        super.init()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            Task { @MainActor in
                self.handlePathChange(path)
            }
        }
        pathMonitor.start(queue: pathMonitorQueue)
    }

    deinit {
        pathMonitor.cancel()
        eventContinuations.values.forEach { $0.finish() }
        openContinuations.values.forEach { $0.finish() }
        closeContinuations.values.forEach { $0.finish() }
    }

    func events() -> AsyncStream<RealtimeEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.eventContinuations.removeValue(forKey: id)
                }
            }
            eventContinuations[id] = continuation
        }
    }

    func opened() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openContinuations.removeValue(forKey: id)
                }
            }
            openContinuations[id] = continuation
        }
    }

    func closed() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.closeContinuations.removeValue(forKey: id)
                }
            }
            closeContinuations[id] = continuation
        }
    }

    func send(event: RealtimeEvent) {
        let eventType = type(of: event).eventType
        if shouldSuppressHistoryEvent(for: eventType) {
            log.debug(
                "Suppressing outbound history event (sync disabled)",
                metadata: ["event": .string(eventType.rawValue)]
            )
            return
        }
        do {
            let text = try RealtimeEventCodec.encodeString(event)
            log.debug("Sending event: \(eventType.rawValue) -> \(text)")
            task?.send(.string(text)) { [log, eventType] error in
                if let error {
                    log.error(
                        "Failed to send event \(eventType.rawValue): \(error.localizedDescription)"
                    )
                }
            }
        } catch {
            log.error(
                "Failed to encode event \(self.eventTypeName(for: event)): \(error.localizedDescription)"
            )
        }
    }

    /// Waits for the realtime connection to reach the `.connected` state.
    /// - Parameter seconds: Maximum time, in seconds, to wait for the connection.
    /// - Returns: `true` if the agent connected within the timeout window, otherwise `false`.
    func waitUntilConnected(timeout seconds: Double = 5) async -> Bool {
        if connectionState == .connected {
            return true
        }

        return await withCheckedContinuation { continuation in
            var hasResumed = false
            let openedStream = self.opened()
            var listener: Task<Void, Never>?

            listener = Task { @MainActor in
                for await _ in openedStream {
                    guard !hasResumed else { return }
                    hasResumed = true
                    continuation.resume(returning: true)
                    return
                }

                guard !hasResumed else { return }
                hasResumed = true
                continuation.resume(returning: false)
            }

            let clampedSeconds = max(0, seconds)
            let nanos = min(UInt64(clampedSeconds * 1_000_000_000), UInt64(Int.max))
            let deadline = DispatchTime.now() + .nanoseconds(Int(nanos))
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else {
                        guard !hasResumed else { return }
                        hasResumed = true
                        listener?.cancel()
                        continuation.resume(returning: false)
                        return
                    }
                    guard !hasResumed else { return }
                    hasResumed = true
                    listener?.cancel()

                    if self.connectionState == .connected {
                        continuation.resume(returning: true)
                    } else {
                        continuation.resume(returning: false)
                    }
                }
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
    func emitWithAck(
        request: RealtimeEvent,
        timeout seconds: Double = 5,
        match: @escaping (RealtimeEvent) -> Bool,
        mapError: @escaping (RealtimeEvent) -> Error?
    ) async throws -> RealtimeEvent {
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
                    w.cont.resume(
                        throwing: NSError(
                            domain: "RealtimeAgent",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Request timed out"]
                        )
                    )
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
            case "http": comps.scheme = "ws"
            default: return nil
            }
        } else {
            return nil
        }
        if comps.path.isEmpty || comps.path == "/" {
            comps.path = "/api/v1/realtime"
        }
        return comps.url
    }

    private func scheduleReconnect(url: URL) {
        reconnectWorkItem?.cancel()
        reconnectAttempts += 1
        let delay: Double = 2
        let work = DispatchWorkItem { [weak self] in
            self?.connect(url: url)
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        log.info(
            "Scheduled reconnect attempt #\(self.reconnectAttempts) in \(delay)s"
        )
    }

    private func listen() {
        guard let task else { return }
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self = self else { return }
                guard task === self.task else { return }
                switch result {
                case .failure:
                    task.cancel()
                case .success(let message):
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            do {
                                let event = try RealtimeEventCodec.decode(data)
                                self.log.debug(
                                    "Received event (string): \(self.eventTypeName(for: event))"
                                )
                                // First, try to satisfy a pending emitWithAck waiter
                                if !self.ackWaiters.isEmpty {
                                    for (key, w) in self.ackWaiters {  // copy-safe iteration
                                        if w.match(event) {
                                            self.ackWaiters.removeValue(forKey: key)
                                            self.log.debug(
                                                "Matched ack waiter for event: \(self.eventTypeName(for: event))"
                                            )
                                            if let err = w.mapError(event) {
                                                self.log.debug(
                                                    "Ack waiter mapped error for event: \(self.eventTypeName(for: event))"
                                                )
                                                w.cont.resume(throwing: err)
                                            } else {
                                                self.log.debug(
                                                    "Ack waiter satisfied by event: \(self.eventTypeName(for: event))"
                                                )
                                                w.cont.resume(returning: event)
                                            }
                                            self.listen()
                                            return
                                        }
                                    }
                                }
                                // Otherwise, forward to general callback
                                self.log.debug(
                                    "Dispatching event to listeners: \(self.eventTypeName(for: event))"
                                )
                                self.dispatch(event: event)
                            } catch {
                                self.log.error(
                                    "Failed to decode string event: \(error.localizedDescription)"
                                )
                            }
                        }
                    case .data(let data):
                        do {
                            let event = try RealtimeEventCodec.decode(data)
                            self.log.debug("Received event (data): \(self.eventTypeName(for: event))")
                            // First, try to satisfy a pending emitWithAck waiter
                            if !self.ackWaiters.isEmpty {
                                for (key, w) in self.ackWaiters {  // copy-safe iteration
                                    if w.match(event) {
                                        self.ackWaiters.removeValue(forKey: key)
                                        self.log.debug(
                                            "Matched ack waiter for event: \(self.eventTypeName(for: event))"
                                        )
                                        if let err = w.mapError(event) {
                                            self.log.debug(
                                                "Ack waiter mapped error for event: \(self.eventTypeName(for: event))"
                                            )
                                            w.cont.resume(throwing: err)
                                        } else {
                                            self.log.debug(
                                                "Ack waiter satisfied by event: \(self.eventTypeName(for: event))"
                                            )
                                            w.cont.resume(returning: event)
                                        }
                                        self.listen()
                                        return
                                    }
                                }
                            }
                            // Otherwise, forward to general callback
                            self.log.debug(
                                "Dispatching event to listeners: \(self.eventTypeName(for: event))"
                            )
                            self.dispatch(event: event)
                        } catch {
                            self.log.error(
                                "Failed to decode data event: \(error.localizedDescription)"
                            )
                        }
                    @unknown default:
                        break
                    }
                    self.listen()
                }
            }
        }
    }

    private func eventTypeName(for event: RealtimeEvent) -> String {
        type(of: event).eventType.rawValue
    }

    func connect(url: URL) {
        manualDisconnect = false
        reconnectAttempts = 0
        guard let wsURL = normalizeWebSocketURL(url) else {
            log.error("invalid URL (expected ws/wss/http/https): \(url.absoluteString)")
            connectionState = .disconnected
            notifyClosed()
            return
        }
        log.info("Connecting to WebSocket: \(wsURL.absoluteString)")
        lastURL = wsURL
        task = session.webSocketTask(with: wsURL)
        task?.resume()
        connectionState = .connecting
        listen()
    }

    func disconnect() {
        log.info("Disconnecting WebSocket")
        log.debug("manualDisconnect set to true (disconnect called)")
        manualDisconnect = true
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        connectionState = .disconnected
        notifyClosed()
        if !ackWaiters.isEmpty {
            let waiters = ackWaiters
            ackWaiters.removeAll()
            let err = NSError(
                domain: "RealtimeAgent",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "WebSocket disconnected"]
            )
            waiters.values.forEach { $0.cont.resume(throwing: err) }
        }
    }

    private func handleAppForegrounded() {
        guard manualDisconnect == false else { return }
        guard let url = lastURL else { return }
        let now = Date()
        if let last = lastForegroundReconnectAt, now.timeIntervalSince(last) < 1 { return }
        lastForegroundReconnectAt = now
        reconnectWorkItem?.cancel()
        reconnectAttempts = 0
        restartConnection(with: url)
    }

    private func handlePathChange(_ path: NWPath) {
        let signature = makePathSignature(path)
        if hasSeenInitialPathUpdate == false {
            hasSeenInitialPathUpdate = true
            lastPathSignature = signature
            return
        }
        if signature == lastPathSignature { return }
        lastPathSignature = signature

        guard manualDisconnect == false else { return }
        guard let url = lastURL else { return }

        if path.status == .satisfied {
            reconnectWorkItem?.cancel()
            reconnectAttempts = 0
            restartConnection(with: url)
        }
    }

    private func restartConnection(with url: URL) {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        let previousTask = task
        log.debug("manualDisconnect set to true (restarting connection)")
        manualDisconnect = true
        previousTask?.cancel(with: .goingAway, reason: nil)
        manualDisconnect = false
        log.debug("manualDisconnect reset to false (restarting connection)")
        cancelAckWaitersDueToReconnect()
        lastURL = url
        task = session.webSocketTask(with: url)
        task?.resume()
        connectionState = .connecting
        listen()
    }

    private func makePathSignature(_ path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map { interface in
            switch interface.type {
            case .other: return "other"
            case .wifi: return "wifi"
            case .cellular: return "cellular"
            case .wiredEthernet: return "ethernet"
            case .loopback: return "loopback"
            @unknown default: return "unknown"
            }
        }.sorted()
        let status: String
        switch path.status {
        case .requiresConnection: status = "requires"
        case .satisfied: status = "satisfied"
        case .unsatisfied: status = "unsatisfied"
        @unknown default: status = "unknown"
        }
        return
            "\(status)-\(path.isExpensive ? 1 : 0)-\(path.isConstrained ? 1 : 0)-\(interfaces.joined(separator: ","))"
    }

    private func cancelAckWaitersDueToReconnect() {
        guard !ackWaiters.isEmpty else { return }
        let waiters = ackWaiters
        ackWaiters.removeAll()
        let err = NSError(
            domain: "RealtimeAgent",
            code: -3,
            userInfo: [NSLocalizedDescriptionKey: "WebSocket reconnecting"]
        )
        waiters.values.forEach { $0.cont.resume(throwing: err) }
    }

    private func handleUnexpectedDisconnect() {
        connectionState = .disconnected
        cancelAckWaitersDueToReconnect()
        notifyClosed()
        if let url = lastURL {
            scheduleReconnect(url: url)
        }
    }

    private func dispatch(event: RealtimeEvent) {
        let eventType = type(of: event).eventType
        if shouldSuppressHistoryEvent(for: eventType) {
            log.debug(
                "Dropping inbound history event (sync disabled)",
                metadata: ["event": .string(eventType.rawValue)]
            )
            return
        }
        for continuation in eventContinuations.values {
            _ = continuation.yield(event)
        }
    }

    private func notifyOpened() {
        for continuation in openContinuations.values {
            _ = continuation.yield(())
        }
    }

    private func notifyClosed() {
        for continuation in closeContinuations.values {
            _ = continuation.yield(())
        }
    }

    private func shouldSuppressHistoryEvent(for eventType: RealtimeEventType) -> Bool {
        guard historySyncEnabled == false else { return false }
        return eventType.rawValue.hasPrefix("conversation.")
    }
}

// MARK: - URLSession Delegate

nonisolated extension RealtimeAgent: URLSessionWebSocketDelegate {
    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol `protocol`: String?
    ) {
        Task { @MainActor [weak self] in
            guard let self, webSocketTask === self.task else { return }
            self.connectionState = .connected
            self.log.info("WebSocket connected: \(webSocketTask.currentRequest?.url?.absoluteString ?? "unknown URL")")
            self.notifyOpened()
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        Task { @MainActor [weak self] in
            guard let self, webSocketTask === self.task else { return }
            self.task = nil
            self.log.info("WebSocket closed (code: \(closeCode.rawValue))")
            if self.manualDisconnect {
                self.log.debug("manualDisconnect is true (socket closed manually)")
                self.manualDisconnect = false
                return
            }
            self.handleUnexpectedDisconnect()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask else { return }
        Task { @MainActor [weak self] in
            guard let self, webSocketTask === self.task else { return }
            self.task = nil
            guard self.manualDisconnect == false else {
                self.log.debug("manualDisconnect reset to false (didCompleteWithError)")
                self.manualDisconnect = false
                return
            }
            if let error = error {
                self.log.error("WebSocket connection error: \(error.localizedDescription)")
            } else {
                self.log.info("WebSocket task completed without error")
            }
            if error == nil {
                return
            }
            self.handleUnexpectedDisconnect()
        }
    }
}
