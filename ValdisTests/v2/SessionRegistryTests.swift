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
            connectionType: .serverBacked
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
        let registry = SessionRegistry()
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

        let _ = try await registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 2)
        }

        let countAfterSecond = await counter.value()
        XCTAssertEqual(countAfterSecond, 1)

        await registry.release(key: key)
        let isEmptyAfterFirstRelease = await recorder.isEmpty()
        XCTAssertTrue(isEmptyAfterFirstRelease)

        let third = try await registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 3)
        }

        XCTAssertEqual(first, third)
        let countAfterThird = await counter.value()
        XCTAssertEqual(countAfterThird, 1)

        await registry.release(key: key)
        await registry.release(key: key)

        let recorded = await recorder.snapshots()
        XCTAssertEqual(recorded, [first])

        let fourth = try await registry.acquire(key: key) {
            await counter.increment()
            return TestSession(id: 4)
        }

        XCTAssertNotEqual(first, fourth)
        let countAfterFourth = await counter.value()
        XCTAssertEqual(countAfterFourth, 2)
    }

    func testConcurrentAcquireSharesCreationTask() async throws {
        let registry = SessionRegistry()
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

        let teardownSnapshots = await recorder.snapshots()
        XCTAssertEqual(teardownSnapshots, [firstSession])
    }

    func testTypeMismatchThrows() async throws {
        let registry = SessionRegistry()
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
        } catch let error as SessionRegistryError {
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

    func testWithSessionReleasesEvenOnThrow() async throws {
        enum SampleError: Error { case boom }

        let registry = SessionRegistry()
        let key = SessionKey(
            capability: .llm,
            providerID: UUID(),
            baseURL: "https://example.com",
            connectionType: .serverBacked
        )

        let recorder = TeardownRecorder()

        do {
            _ = try await registry.withSession(
                key: key,
                create: {
                    TestSession(id: 1)
                },
                onTeardown: { session in
                    await recorder.record(session)
                }
            ) { (_: TestSession) async throws -> Int in
                throw SampleError.boom
            }
            XCTFail("Expected error")
        } catch let error as SampleError {
            XCTAssertEqual(error, .boom)
        }

        try? await Task.sleep(nanoseconds: 10_000_000)
        let snapshots = await recorder.snapshots()
        XCTAssertEqual(snapshots, [TestSession(id: 1)])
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
