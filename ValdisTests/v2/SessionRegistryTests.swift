import XCTest
@testable import Valdis

@MainActor
final class SessionRegistryTests: XCTestCase {
    func testSessionKeyHashAndEquality() {
        let providerID = UUID()
        let descriptor = ProviderDescriptor(
            id: providerID,
            kind: .serverBacked,
            baseURL: "https://example.com",
        )

        let keyA = SessionKey(
            capability: .llm,
            providerID: providerID,
            descriptor: descriptor
        )
        let keyB = SessionKey(
            capability: .llm,
            providerID: providerID,
            descriptor: descriptor
        )
        let keyC = SessionKey(
            capability: .stt,
            providerID: providerID,
            descriptor: descriptor
        )
        var descriptorWithDifferentURL = descriptor
        descriptorWithDifferentURL.baseURL = "https://alt.example.com"
        let keyD = SessionKey(
            capability: .llm,
            providerID: providerID,
            descriptor: descriptorWithDifferentURL
        )

        XCTAssertEqual(keyA, keyB)
        XCTAssertEqual(keyA.hashValue, keyB.hashValue)
        XCTAssertNotEqual(keyA, keyC)
        XCTAssertNotEqual(keyA, keyD)

        let keySet = Set([keyA, keyB, keyC, keyD])
        XCTAssertEqual(keySet.count, 3)
    }

    func testAcquireReusesSessionAndTearsDownOnLastRelease() async throws {
        let registry = LegacySessionRegistry()
        let key = SessionKey(
            capability: .llm,
            providerID: UUID(),
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )

        let recorder = TeardownRecorder()
        let counter = Counter()

        let first = try await registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 1)
        } onTeardown: { session in
            await recorder.record(session)
        }

        let second = try await registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 2)
        }

        XCTAssertEqual(first, second)
        let creations = await counter.value()
        XCTAssertEqual(creations, 1)

        await registry.release(key: key)
        await registry.release(key: key)
        let teardownSnapshots = await recorder.snapshots()
        XCTAssertTrue(teardownSnapshots.isEmpty)

        await registry.reset(capability: .llm)
        let teardownAfterReset = await recorder.snapshots()
        XCTAssertEqual(teardownAfterReset, [first])

        let third = try await registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 3)
        }

        XCTAssertNotEqual(first, third)
        let creationsAfterReset = await counter.value()
        XCTAssertEqual(creationsAfterReset, 2)
    }

    func testConcurrentAcquireSharesCreationTask() async throws {
        let registry = LegacySessionRegistry()
        let key = SessionKey(
            capability: .llm,
            providerID: UUID(),
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )

        let recorder = TeardownRecorder()
        let counter = Counter()

        async let first: TestSession = registry.acquire(key: key) {
            await counter.increment()
            try await Task.sleep(nanoseconds: 50_000_000)
            return TestSession(id: 1)
        } onTeardown: { session in
            await recorder.record(session)
        }

        async let second: TestSession = registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 2)
        }

        let (firstSession, secondSession) = try await (first, second)
        XCTAssertEqual(firstSession, secondSession)
        let counterValue = await counter.value()
        XCTAssertEqual(counterValue, 1)

        await registry.release(key: key)
        await registry.release(key: key)
        let teardownSnapshotsBeforeReset = await recorder.snapshots()
        XCTAssertTrue(teardownSnapshotsBeforeReset.isEmpty)

        await registry.reset(capability: .llm)
        let teardownSnapshots = await recorder.snapshots()
        XCTAssertEqual(teardownSnapshots, [firstSession])
    }

    func testTypeMismatchThrows() async throws {
        let registry = LegacySessionRegistry()
        let key = SessionKey(
            capability: .llm,
            providerID: nil,
            baseURL: "",
            connectionType: .http
        )

        _ = try await registry.acquire(key: key) {
            TestSession(id: 1)
        }

        do {
            let _: Int = try await registry.acquire(key: key) {
                42
            }
            XCTFail("Expected type mismatch")
        } catch let error as LegacySessionRegistryError {
            XCTAssertEqual(
                error,
                .typeMismatch(
                    expected: String(reflecting: Int.self),
                    actual: String(reflecting: TestSession.self)
                )
            )
        }

        await registry.release(key: key)
    }
}

private struct TestSession: Equatable, Sendable {
    var id: Int
}

private actor TeardownRecorder {
    private var storage: [TestSession] = []

    func record(_ session: TestSession) {
        storage.append(session)
    }

    func isEmpty() -> Bool {
        storage.isEmpty
    }

    func snapshots() -> [TestSession] {
        storage
    }
}

private actor Counter {
    private var storage = 0

    func increment() {
        storage += 1
    }

    func value() -> Int {
        storage
    }
}
