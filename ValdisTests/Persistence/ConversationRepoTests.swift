import XCTest
@testable import Valdis

@MainActor
final class ConversationRepoTests: XCTestCase {
    func testConcurrentStreamingResetsPublishIdleOnlyOnce() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), repo = storage.conversations
        let id = try await repo.create(state: .streaming)
        let changes = await repo.observe(id: id, replayCurrent: false)
        async let stop = repo.resetStreamingState(conversationId: id)
        async let failedDeletion = repo.resetStreamingState(conversationId: id)
        let winners = try await [stop, failedDeletion].compactMap { $0 }
        XCTAssertEqual(winners.map(\.state), [.idle])
        XCTAssertEqual(winners.first?.id, id)

        // Mark the end of the buffered notifications without relying on a quiet interval.
        try await repo.updateState(conversationId: id, state: .error)
        let drained = expectation(description: "Read reset notifications and marker")
        let reader = Task {
            var states: [ConversationState] = []
            for await snapshot in changes.prefix(3) {
                if let snapshot { states.append(snapshot.state) }
                if snapshot?.state == .error { break }
            }
            drained.fulfill()
            return states
        }
        await fulfillment(of: [drained], timeout: 5)
        reader.cancel()
        let states = await reader.value
        XCTAssertEqual(states, [.idle, .error])
    }
}
