import Logging
import XCTest
@testable import Valdis

@MainActor
final class SelectionWindowLifecycleTests: XCTestCase {
    func testApplyCapabilitySelectionUpdatesRegistry() async {
        let lifecycle = SelectionWindowLifecycle()
        let recorder = SelectionRecorder()

        let client = CapabilitySessionRegistryClient(
            updateSelection: { selection in
                await recorder.record(selection)
            },
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            sessionEvents: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            llmSession: {
                XCTFail("llmSession should not be called")
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
            },
            sttSession: {
                XCTFail("sttSession should not be called")
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            },
            ttsSession: {
                XCTFail("ttsSession should not be called")
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
            },
            reset: { _ in },
            existingLLMSession: { nil },
            existingSTTSession: { nil },
            existingTTSSession: { nil }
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

        let client = CapabilitySessionRegistryClient(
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
            events: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            sessionEvents: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            llmSession: {
                XCTFail("llmSession should not be called")
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
            },
            sttSession: {
                XCTFail("sttSession should not be called")
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
            },
            ttsSession: {
                XCTFail("ttsSession should not be called")
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
            },
            reset: { _ in },
            existingLLMSession: { nil },
            existingSTTSession: { nil },
            existingTTSSession: { nil }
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
