import ComposableArchitecture
@testable import Valdis
import XCTest

final class SelectionObservationClientTests: XCTestCase {
    func testRestartsStreamAfterFinish() async {
        let controller = SelectionStreamController()
        let selectionClient = SelectionClient(
            stream: {
                await controller.makeStream()
            }
        )
        let client = SelectionObservationClient.live(selectionClient: selectionClient)

        // First observation
        let stream1 = await client.observe(.llm)
        var iterator1 = stream1.makeAsyncIterator()
        await Task.yield()

        // initial replay is nil
        let initialValue = await iterator1.next()
        XCTAssertNil(initialValue ?? nil)

        let firstProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "https://example.com",
            authKind: .none
        )
        await controller.send(selection: CapabilitySessionSelection(llm: firstProvider), to: 0)

        guard let firstValue = await iterator1.next() else {
            return XCTFail("Expected first provider value")
        }
        XCTAssertEqual(firstValue?.id, firstProvider.id)

        await controller.finish(id: 0)
        await Task.yield()

        // Second observation should start a new selection stream
        let stream2 = await client.observe(.llm)
        var iterator2 = stream2.makeAsyncIterator()
        await Task.yield()

        let replayedSelection = await iterator2.next()
        XCTAssertEqual(replayedSelection??.id, firstProvider.id)

        let secondProvider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server 2",
            baseURL: "https://example.org",
            authKind: .none
        )
        await controller.send(selection: CapabilitySessionSelection(llm: secondProvider), to: 1)

        guard let secondValue = await iterator2.next() else {
            return XCTFail("Expected second provider value")
        }
        XCTAssertEqual(secondValue?.id, secondProvider.id)
    }
}

private actor SelectionStreamController {
    typealias Continuation = AsyncThrowingStream<SelectionClientEvent, Error>.Continuation

    private var continuations: [Int: Continuation] = [:]
    private var nextID = 0

    func makeStream() -> AsyncThrowingStream<SelectionClientEvent, Error> {
        let id = nextID
        nextID += 1
        return AsyncThrowingStream { continuation in
            Task {
                await self.register(continuation, for: id)
            }
        }
    }

    private func register(_ continuation: Continuation, for id: Int) async {
        continuations[id] = continuation
    }

    func send(selection: CapabilitySessionSelection, to id: Int) async {
        continuations[id]?.yield(.selectionApplied(selection))
    }

    func finish(id: Int) async {
        continuations[id]?.finish()
        continuations[id] = nil
    }

}
