import ComposableArchitecture
import Dependencies
import Foundation
import XCTestDynamicOverlay

struct AlertDescriptor: Equatable, Sendable {
    var title: String
    var message: String
    var dismissTitle: String
    var primaryAction: PrimaryAction?

    init(
        title: String,
        message: String,
        dismissTitle: String = "OK",
        primaryAction: PrimaryAction? = nil
    ) {
        self.title = title
        self.message = message
        self.dismissTitle = dismissTitle
        self.primaryAction = primaryAction
    }

    struct PrimaryAction: Equatable, Sendable {
        var title: String
        var intent: Intent
    }

    enum Intent: Equatable, Sendable {
        case openLlmSettings
    }
}

struct AlertClient: Sendable {
    var present: @Sendable (_ descriptor: AlertDescriptor) async -> Void
    var dismiss: @Sendable () async -> Void
}

extension AlertClient {
    static func makePayloadLimitAlert(for block: RealtimeBlock) -> AlertDescriptor {
        let limitKiB = formatKiB(block.payloadLimitBytes)
        let payloadKiB = formatKiB(block.payloadBytes)
        var messageParts: [String] = []
        var headline = "The realtime websocket closed after sending a \(blockKindDescription(block.kind)) payload"
        if let payloadKiB {
            headline += " (~\(payloadKiB) KiB)"
        }
        if let limitKiB {
            headline += " against the \(limitKiB) KiB realtime limit"
        }
        headline += "."
        messageParts.append(headline)

        if let closeDetail = closeDetail(block) {
            messageParts.append(closeDetail)
        }

        messageParts.append(
            "Lower the realtime payload limit slider in LLM provider settings to force smaller chunks, then retry."
        )

        return AlertDescriptor(
            title: "Realtime payload too large",
            message: messageParts.joined(separator: " "),
            dismissTitle: "Dismiss",
            primaryAction: .init(
                title: "Open LLM settings",
                intent: .openLlmSettings
            )
        )
    }

    static let unimplemented = Self(
        present: { _ in
            XCTFail("AlertClient.present is unimplemented")
        },
        dismiss: {
            XCTFail("AlertClient.dismiss is unimplemented")
        }
    )

    static let noop = Self(
        present: { _ in },
        dismiss: { }
    )

    static func live(store: StoreOf<AlertFeature>) -> Self {
        Self(
            present: { descriptor in
                await MainActor.run {
                    _ = store.send(.present(descriptor))
                }
            },
            dismiss: {
                await MainActor.run {
                    _ = store.send(.dismiss)
                }
            }
        )
    }

    static func live(
        store: StoreOf<AlertFeature>,
        realtimeBlocksRegistry: RealtimeBlocksRegistry
    ) -> Self {
        let client = live(store: store)
        Task {
            await realtimeBlocksRegistry.setBlockHandler { block in
                guard shouldShowPayloadLimitAlert(for: block) else { return }
                await client.present(
                    AlertClient.makePayloadLimitAlert(for: block)
                )
            }
        }
        return client
    }
}

private func formatKiB(_ bytes: Int?) -> Int? {
    guard let bytes, bytes > 0 else { return nil }
    let kib = Int((Double(bytes) / 1024).rounded())
    return max(kib, 1)
}

private func blockKindDescription(_ kind: RealtimeBlockKind) -> String {
    switch kind {
    case .historySync:
        return "history sync"
    case .conversationList:
        return "conversation list"
    case .messageCreate:
        return "message send"
    }
}

private func closeDetail(_ block: RealtimeBlock) -> String? {
    if let code = block.closeCode, code > 0 {
        if let reason = block.closeReason, reason.isEmpty == false {
            return "Server response: \(reason) (\(code))."
        }
        return "Server response code: \(code)."
    }
    if let reason = block.closeReason, reason.isEmpty == false {
        return "Server response: \(reason)."
    }
    if let error = block.errorDescription, error.isEmpty == false {
        return "Error: \(error)."
    }
    return nil
}

private func shouldShowPayloadLimitAlert(for block: RealtimeBlock) -> Bool {
    if let code = block.closeCode,
        code == URLSessionWebSocketTask.CloseCode.messageTooBig.rawValue
    {
        return true
    }
    if let reason = block.closeReason?.lowercased(),
        reason.contains("too large") || reason.contains("too big")
    {
        return true
    }
    if let payload = block.payloadBytes,
        let limit = block.payloadLimitBytes,
        payload >= limit
    {
        return true
    }
    return false
}

private enum AlertClientKey: DependencyKey, TestDependencyKey {
    static let liveValue: AlertClient = .unimplemented
    static let testValue: AlertClient = .noop
    static let previewValue: AlertClient = .noop
}

extension DependencyValues {
    var alertClient: AlertClient {
        get { self[AlertClientKey.self] }
        set { self[AlertClientKey.self] = newValue }
    }
}
