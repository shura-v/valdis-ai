import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureAttachmentIntakeTests: XCTestCase {
    func testPasteRequestCreatesPasteJobAndDispatchesDelegate() async {
        let jobID = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
        let store = TestStore(initialState: ChatRootFeature.AttachmentIntakeFeature.State()) {
            ChatRootFeature.AttachmentIntakeFeature()
        } withDependencies: {
            $0.uuid = IdGenerator { jobID }
        }

        let first = Data([0x01])
        let second = Data([0x02])

        await store.send(
            .requestIngest(
                .init(
                    payload: .paste([first, second], skippedCount: 1),
                    availableSlots: 2
                )
            )
        ) {
            $0.jobs[jobID] = .init(
                owner: .draft(.newConversation),
                conversationIdAtStart: nil,
                phase: .running,
                source: .paste,
                error: ""
            )
        }

        await store.receive(.delegate(.ingestPastedItems(jobID, [first, second], skippedCount: 1)))
    }

    func testPasteRequestAtCapacityEmitsLimitWithoutCreatingJob() async {
        let callbackID = UUID(uuidString: "00000000-0000-0000-0000-000000000202")!
        let store = TestStore(initialState: ChatRootFeature.AttachmentIntakeFeature.State()) {
            ChatRootFeature.AttachmentIntakeFeature()
        } withDependencies: {
            $0.uuid = IdGenerator { callbackID }
        }

        await store.send(
            .requestIngest(
                .init(
                    payload: .paste([Data([0xAA])], skippedCount: 0),
                    availableSlots: 0
                )
            )
        )

        await store.receive(.delegate(.limitExceeded))
        await store.receive(.delegate(.ingestPastedItems(callbackID, [], skippedCount: 0)))
        XCTAssertTrue(store.state.jobs.isEmpty)
    }

    func testDropRequestCreatesDropJobAndDispatchesDelegate() async {
        let jobID = UUID(uuidString: "00000000-0000-0000-0000-000000000303")!
        let store = TestStore(initialState: ChatRootFeature.AttachmentIntakeFeature.State()) {
            ChatRootFeature.AttachmentIntakeFeature()
        } withDependencies: {
            $0.uuid = IdGenerator { jobID }
        }

        let first = Data([0x0A])
        let second = Data([0x0B])

        await store.send(
            .requestIngest(
                .init(
                    payload: .dragAndDrop([first, second], skippedCount: 1),
                    availableSlots: 2
                )
            )
        ) {
            $0.jobs[jobID] = .init(
                owner: .draft(.newConversation),
                conversationIdAtStart: nil,
                phase: .running,
                source: .dragAndDrop,
                error: ""
            )
        }

        await store.receive(.delegate(.ingestDroppedItems(jobID, [first, second], skippedCount: 1)))
    }

    func testDropRequestAtCapacityEmitsLimitWithoutCreatingJob() async {
        let callbackID = UUID(uuidString: "00000000-0000-0000-0000-000000000404")!
        let store = TestStore(initialState: ChatRootFeature.AttachmentIntakeFeature.State()) {
            ChatRootFeature.AttachmentIntakeFeature()
        } withDependencies: {
            $0.uuid = IdGenerator { callbackID }
        }

        await store.send(
            .requestIngest(
                .init(
                    payload: .dragAndDrop([Data([0xCC])], skippedCount: 0),
                    availableSlots: 0
                )
            )
        )

        await store.receive(.delegate(.limitExceeded))
        await store.receive(.delegate(.ingestDroppedItems(callbackID, [], skippedCount: 0)))
        XCTAssertTrue(store.state.jobs.isEmpty)
    }
}
