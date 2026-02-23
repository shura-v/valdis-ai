import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureAttachmentIntakeTests: XCTestCase {
    func testBinaryDataRequestCreatesJobAndDispatchesDelegate() async {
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
                    payload: .binaryData([first, second], skippedCount: 1),
                    availableSlots: 2
                )
            )
        ) {
            $0.jobs[jobID] = .init(
                owner: .draft(.newConversation),
                conversationIdAtStart: nil,
                phase: .running,
                error: ""
            )
        }

        await store.receive(.delegate(.ingestItems(jobID, [first, second], skippedCount: 1)))
    }

    func testBinaryDataRequestAtCapacityEmitsLimitWithoutCreatingJob() async {
        let callbackID = UUID(uuidString: "00000000-0000-0000-0000-000000000202")!
        let store = TestStore(initialState: ChatRootFeature.AttachmentIntakeFeature.State()) {
            ChatRootFeature.AttachmentIntakeFeature()
        } withDependencies: {
            $0.uuid = IdGenerator { callbackID }
        }

        await store.send(
            .requestIngest(
                .init(
                    payload: .binaryData([Data([0xAA])], skippedCount: 0),
                    availableSlots: 0
                )
            )
        )

        await store.receive(.delegate(.limitExceeded))
        await store.receive(.delegate(.ingestItems(callbackID, [], skippedCount: 0)))
        XCTAssertTrue(store.state.jobs.isEmpty)
    }
}
