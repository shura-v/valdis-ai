import Dependencies
import Foundation
import IssueReporting

struct AvatarControlClient: Sendable {
    var playAnimation: @Sendable (_ animation: AvatarAnimation) async -> Void
    var setSpeak: @Sendable (_ level: Float) async -> Void
    var setSmile: @Sendable (_ level: Float) async -> Void
}

extension AvatarControlClient {
    static let unimplemented = AvatarControlClient(
        playAnimation: { animation in
            reportIssue("AvatarControlClient.playAnimation(\(animation)) is unimplemented")
        },
        setSpeak: { level in
            reportIssue("AvatarControlClient.setSpeak(\(level)) is unimplemented")
        },
        setSmile: { level in
            reportIssue("AvatarControlClient.setSmile(\(level)) is unimplemented")
        }
    )

    static let testValue = AvatarControlClient(
        playAnimation: { _ in },
        setSpeak: { _ in },
        setSmile: { _ in }
    )

    static func live(control: AvatarControlling) -> AvatarControlClient {
        AvatarControlClient(
            playAnimation: { animation in
                await MainActor.run {
                    control.playAnimation(animation)
                }
            },
            setSpeak: { level in
                await MainActor.run {
                    control.setSpeak(level: level)
                }
            },
            setSmile: { level in
                await MainActor.run {
                    control.setSmile(level: level)
                }
            }
        )
    }
}

private enum AvatarControlClientKey: DependencyKey, TestDependencyKey {
    static let liveValue: AvatarControlClient = .unimplemented
    static let testValue: AvatarControlClient = .testValue
    static let previewValue: AvatarControlClient = .testValue
}

extension DependencyValues {
    var avatarControl: AvatarControlClient {
        get { self[AvatarControlClientKey.self] }
        set { self[AvatarControlClientKey.self] = newValue }
    }
}
