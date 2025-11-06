import Logging
import XCTest
@testable import Valdis

@MainActor
final class SelectionWindowLifecycleTests: XCTestCase {
    func testApplyCapabilitySelectionUpdatesRegistry() async {
        let lifecycle = SelectionWindowLifecycle()
        let recorder = SelectionRecorder()

        let client = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { selection in
                await recorder.record(selection)
            },
            reset: { _ in }
        )

        let selection = CapabilitySessionSelection(
            llm: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: ProviderKind.ollama.label,
                baseURL: "http://ollama.local",
                authKind: .none,
                keychainRef: "",
                updatedAt: Date(timeIntervalSince1970: 0)
            ),
            stt: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: ProviderKind.whisper.label,
                baseURL: "http://localhost",
                authKind: .none,
                keychainRef: "",
                updatedAt: Date(timeIntervalSince1970: 0)
            ),
            tts: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: ProviderKind.apple.label,
                baseURL: "",
                authKind: .none,
                keychainRef: "",
                updatedAt: Date(timeIntervalSince1970: 0)
            )
        )

        lifecycle.applyCapabilitySelection(
            selection,
            using: client,
            logger: Logger(label: "SelectionLifecycleTests")
        )

        await recorder.waitForCount(1)
        let values = await recorder.values()
        XCTAssertEqual(values, [selection])
    }

    func testApplyCapabilitySelectionCancelsPreviousTask() async {
        let lifecycle = SelectionWindowLifecycle()
        let recorder = SelectionRecorder()
        let cancellations = LockedValue<Int>(0)

        let firstSelection = CapabilitySessionSelection(
            llm: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: ProviderKind.ollama.label,
                baseURL: "http://ollama.primary",
                authKind: .none,
                keychainRef: "",
                updatedAt: Date(timeIntervalSince1970: 0)
            )
        )
        let secondSelection = CapabilitySessionSelection(
            llm: ProviderSnapshot(
                id: UUID(),
                capability: .llm,
                kind: .ollama,
                label: ProviderKind.ollama.label,
                baseURL: "http://ollama.backup",
                authKind: .none,
                keychainRef: "",
                updatedAt: Date(timeIntervalSince1970: 0)
            )
        )

        let client = CapabilitySessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withLlmSession: { _, _ in },
            withLlmLease: { _, _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _, _ in },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { selection in
                try await withTaskCancellationHandler {
                    if selection == firstSelection {
                        do {
                            try await Task.sleep(nanoseconds: 200_000_000)
                            await recorder.record(selection)
                        } catch is CancellationError {
                            return
                        }
                    } else {
                        await recorder.record(selection)
                    }
                } onCancel: {
                    cancellations.withValue { $0 += 1 }
                }
            },
            reset: { _ in }
        )

        lifecycle.applyCapabilitySelection(
            firstSelection,
            using: client,
            logger: Logger(label: "SelectionLifecycleTests")
        )

        try? await Task.sleep(nanoseconds: 50_000_000)

        lifecycle.applyCapabilitySelection(
            secondSelection,
            using: client,
            logger: Logger(label: "SelectionLifecycleTests")
        )

        await recorder.waitForCount(1)
        let values = await recorder.values()
        XCTAssertEqual(values, [secondSelection])
        XCTAssertEqual(cancellations.get(), 1)
    }
}

private actor SelectionRecorder {
    private var selections: [CapabilitySessionSelection] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func record(_ selection: CapabilitySessionSelection) {
        selections.append(selection)
        resumeWaitersIfNeeded()
    }

    func waitForCount(_ count: Int) async {
        if selections.count >= count {
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append((count, continuation))
        }
    }

    func values() -> [CapabilitySessionSelection] {
        selections
    }

    private func resumeWaitersIfNeeded() {
        guard waiters.isEmpty == false else { return }

        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for waiter in waiters {
            if selections.count >= waiter.0 {
                waiter.1.resume()
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }
}
