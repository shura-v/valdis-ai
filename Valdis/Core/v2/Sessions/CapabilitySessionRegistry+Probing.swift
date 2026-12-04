import Foundation
import Logging

extension CapabilitySessionRegistry {
    internal func refreshSttHealth() async {
        await performPeriodicProbe(for: .stt)
    }

    internal func markConnectionReady(
        capability: Capability,
        updating extraMutation: (@Sendable (inout SessionState) -> Void)? = nil
    ) async {
        await updateState(for: capability) { state in
            extraMutation?(&state)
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
                    let resourceID = try selectedSttResourceID()
                    let health = try await session.health(resourceID: resourceID)
                    guard isCurrentEntry(
                        entry,
                        matching: session,
                        snapshot: entry.snapshot
                    ), isSelectedSttResource(resourceID) else { return }
                    await applySttHealth(
                        health,
                        resourceID: resourceID,
                        session: session,
                        snapshot: entry.snapshot
                    )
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
