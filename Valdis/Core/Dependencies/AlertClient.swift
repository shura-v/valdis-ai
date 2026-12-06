import ComposableArchitecture
import Dependencies
import IssueReporting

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
        case openMicrophoneSettings
    }
}

struct AlertClient: Sendable {
    var present: @Sendable (_ descriptor: AlertDescriptor) async -> Void
    var dismiss: @Sendable () async -> Void
}

extension AlertClient {
    static let unimplemented = Self(
        present: { _ in
            reportIssue("AlertClient.present is unimplemented")
        },
        dismiss: {
            reportIssue("AlertClient.dismiss is unimplemented")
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
