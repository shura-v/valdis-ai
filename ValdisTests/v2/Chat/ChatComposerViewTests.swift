import SwiftUI
import XCTest

@testable import Valdis

@MainActor
final class ChatComposerViewTests: XCTestCase {
    func testMainButtonDisabledWhileAttachmentIntakeInFlight() {
        let view = makeComposer(
            text: "hello",
            isEditing: false,
            isAttachmentIntakeInFlight: true
        )

        XCTAssertTrue(view.isMainButtonDisabled)
    }

    func testMainButtonEnabledAfterAttachmentIntakeCompletes() {
        let view = makeComposer(
            text: "hello",
            isEditing: false,
            isAudioRecording: false,
            isAttachmentIntakeInFlight: false
        )

        XCTAssertFalse(view.isMainButtonDisabled)
    }

    func testMainButtonStaysEnabledForAudioStopDuringAttachmentIntake() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            isAudioRecording: true,
            isAttachmentIntakeInFlight: true
        )

        XCTAssertEqual(view.mainButtonMode, .audioStop)
        XCTAssertFalse(view.isMainButtonDisabled)
    }
}

private extension ChatComposerViewTests {
    func makeComposer(
        text: String,
        isEditing: Bool,
        isAudioRecording: Bool = false,
        isAttachmentIntakeInFlight: Bool
    ) -> ChatComposerView {
        ChatComposerView(
            text: .constant(text),
            interaction: .constant(.messages),
            isStopInferenceEnabled: false,
            isPauseEnabled: false,
            isEditing: isEditing,
            onSend: {},
            onStopInference: {},
            onToggleMute: {},
            onCancel: {},
            isAudioRecording: isAudioRecording,
            isAudioStarting: false,
            isAudioStopping: false,
            onStartAudio: {},
            onStopAudio: {},
            speechStatus: .idle,
            isSpeechPaused: false,
            isAttachmentIntakeInFlight: isAttachmentIntakeInFlight
        )
    }
}
