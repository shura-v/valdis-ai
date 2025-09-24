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

@MainActor
final class RealtimeAgent: ObservableObject {
    private var task: URLSessionWebSocketTask?
    private let session = URLSession(configuration: .default)

    var onEvent: ((RealtimeEvent) -> Void)?
    var onClose: (() -> Void)?

    func send(event: RealtimeEvent) {
        guard let text = try? RealtimeEventCodec.encodeString(event) else { return }
        task?.send(.string(text)) { error in
            if let error = error {
                print("Send error: \(error)")
            }
        }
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
                case .success(let message):
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8),
                           let event = try? RealtimeEventCodec.decode(data) {
                            self.onEvent?(event)
                        }
                    case .data(let data):
                        if let event = try? RealtimeEventCodec.decode(data) {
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
        task = session.webSocketTask(with: url)
        task?.resume()
        listen()
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        onClose?()
    }
}
