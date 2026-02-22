import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureAudioAutosubmitTests: XCTestCase {
    func testAudioAutosubmitIsBufferedAndMicSuppressedWhileIntakeInFlight() async {
        let jobID = UUID()
        var initialState = ChatRootFeature.State()
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.newConversation),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        store.exhaustivity = .off

        await store.send(.audio(.delegate(.sendMessage("hello from stt")))) {
            $0.pendingAudioAutosubmit = .init(
                text: "hello from stt",
                conversationId: nil
            )
        }

        await store.receive(.audio(.pauseForPlayback)) {
            $0.audio.isSuppressed = true
        }
    }

    func testBufferedAudioAutosubmitIsFlushedAfterIntakeCompletion() async {
        let jobID = UUID()
        let conversationID = UUID()
        var initialState = ChatRootFeature.State()
        initialState.audio.isSuppressed = true
        initialState.conversation.activeConversationId = conversationID
        initialState.pendingAudioAutosubmit = .init(
            text: "hello from stt",
            conversationId: conversationID
        )
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.newConversation),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        store.exhaustivity = .off

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    source: .gallery,
                    added: [],
                    skippedCount: 0,
                    jobId: jobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[jobID] = nil
            $0.pendingAudioAutosubmit = nil
        }

        await store.skipReceivedActions()
        XCTAssertFalse(store.state.audio.isSuppressed)
    }

    func testBufferedAudioAutosubmitIsDroppedAfterConversationSwitch() async {
        let conversationA = UUID()
        let conversationB = UUID()
        let jobID = UUID()
        var initialState = ChatRootFeature.State()
        initialState.audio.isSuppressed = true
        initialState.conversation.activeConversationId = conversationB
        initialState.pendingAudioAutosubmit = .init(
            text: "hello from stt",
            conversationId: conversationA
        )
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.newConversation),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )

        let store = makeChatRootFeatureTestStore(initialState: initialState)
        store.exhaustivity = .off

        await store.send(
            ._attachmentIntakeCompleted(
                .init(
                    source: .gallery,
                    added: [],
                    skippedCount: 0,
                    jobId: jobID
                )
            )
        ) {
            $0.attachmentIntake.jobs[jobID] = nil
            $0.pendingAudioAutosubmit = nil
        }

        await store.skipReceivedActions()
        XCTAssertFalse(store.state.audio.isSuppressed)
    }

    func testAudioAutosubmitKeepsFirstBufferedMessageDuringIntakeOverlap() async {
        let jobID = UUID()
        var initialState = ChatRootFeature.State()
        initialState.attachmentIntake.jobs[jobID] = .init(
            owner: .draft(.newConversation),
            conversationIdAtStart: nil,
            phase: .running,
            source: .gallery,
            error: ""
        )
        let store = makeChatRootFeatureTestStore(initialState: initialState)
        store.exhaustivity = .off

        await store.send(.audio(.delegate(.sendMessage("first")))) {
            $0.pendingAudioAutosubmit = .init(
                text: "first",
                conversationId: nil
            )
        }
        await store.receive(.audio(.pauseForPlayback)) {
            $0.audio.isSuppressed = true
        }

        await store.send(.audio(.delegate(.sendMessage("second"))))
        XCTAssertEqual(store.state.pendingAudioAutosubmit?.text, "first")
    }
}
