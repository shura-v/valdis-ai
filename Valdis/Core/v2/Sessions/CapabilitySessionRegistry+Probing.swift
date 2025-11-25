import Foundation
import Logging

extension CapabilitySessionRegistry {
    internal func markConnectionReady(capability: Capability) async {
        if capability == .llm {
            cancelLlmHandshakeRetry()
        }
        await updateState(for: capability) { state in
            state.phase = .connected
            state.failure = nil
        }
        let currentState = await sessionStateRegistry.currentState(for: capability)
        logger.info(
            "capability_connection_ready",
            metadata: [
                "capability": .string(capability.rawValue),
                "providerID": .string(currentState.provider?.id.uuidString ?? "nil")
            ]
        )
        await schedulePeriodicProbe(for: capability, immediate: false)
    }

    internal func cancelLlmHandshakeRetry() {
        llmHandshakeRetryTask?.cancel()
        llmHandshakeRetryTask = nil
    }

    internal func scheduleLlmHandshakeRetry() {
        llmHandshakeRetryTask?.cancel()
        let delay = policy.retryPolicy.delay
        llmHandshakeRetryTask = Task { [weak self] in
            guard let self else { return }
            if delay > .zero {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
            }
            await self.runLlmHandshakeRetry()
        }
    }

    internal func runLlmHandshakeRetry() async {
        defer { llmHandshakeRetryTask = nil }
        if let entry = llmConnection,
           let session = await resolveSession(from: entry) {
            await performLlmHandshake(
                session: session,
                snapshot: entry.snapshot
            )
        } else {
            do {
                try await ensureSession(for: .llm)
            } catch {
                logger.error(
                    "llm_handshake_retry_failed",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
    }

    internal func schedulePeriodicProbe(for capability: Capability, immediate: Bool) async {
        guard let interval = policy.periodicProbeInterval, interval > .zero else {
            cancelPeriodicProbe(for: capability)
            return
        }

        periodicProbeTasks[capability]?.cancel()

        let task = Task { [weak self] in
            guard let self else { return }

            if immediate {
                await self.performPeriodicProbe(for: capability)
            }

            while Task.isCancelled == false {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }

                if Task.isCancelled { return }
                await self.performPeriodicProbe(for: capability)
            }
        }

        periodicProbeTasks[capability] = task
    }

    internal func cancelPeriodicProbe(for capability: Capability) {
        periodicProbeTasks[capability]?.cancel()
        periodicProbeTasks.removeValue(forKey: capability)
    }

    internal func performPeriodicProbe(for capability: Capability) async {
        switch capability {
        case .llm:
            guard selectedLlmProvider != nil else {
                cancelPeriodicProbe(for: .llm)
                return
            }
            if let entry = llmConnection,
                let session = await resolveSession(from: entry)
            {
                do {
                    _ = try await session.listModels(LlmModelListRequest(requestID: UUID()))
                } catch {
                    await handleLlmPeriodicProbeFailure(
                        session: session,
                        snapshot: entry.snapshot,
                        error: error
                    )
                }
            } else {
                _ = try? await ensureSession(for: .llm)
            }

        case .stt:
            guard selectedSttProvider != nil else {
                cancelPeriodicProbe(for: .stt)
                return
            }
            if let entry = sttConnection,
                let session = await resolveSession(from: entry)
            {
                do {
                    try await session.listModels(SttModelListRequest(requestID: UUID()))
                } catch {
                    await handleSttPeriodicProbeFailure(
                        session: session,
                        snapshot: entry.snapshot,
                        error: error,
                        connectionEntry: entry
                    )
                }
            } else {
                try? await ensureSession(for: .stt)
            }

        case .tts:
            guard selectedTtsProvider != nil else {
                cancelPeriodicProbe(for: .tts)
                return
            }
            if let entry = ttsConnection,
                let session = await resolveSession(from: entry)
            {
                do {
                    try await session.listModels(TtsModelListRequest(requestID: UUID()))
                } catch {
                    await handleTtsPeriodicProbeFailure(
                        session: session,
                        snapshot: entry.snapshot,
                        error: error,
                        connectionEntry: entry
                    )
                }
            } else {
                _ = try? await ensureSession(for: .tts)
            }

        }
    }
}
