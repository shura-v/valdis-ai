import Foundation
import Logging

extension CapabilitySessionRegistry {
    internal func refreshInventory(capability: Capability) async {
        let state = await sessionStateRegistry.currentState(for: capability)
        if capability == .tts, state.provider?.kind == .apple {
            await ttsVoiceCacheInvalidator()
        }

        switch state.phase {
        case .connecting:
            logger.debug(
                "refresh_inventory_skip_connecting",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "phase": .string(state.phase.rawValue)
                ]
            )
            return

        case .disconnecting:
            logger.debug(
                "refresh_inventory_skip_disconnecting",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "phase": .string(state.phase.rawValue)
                ]
            )
            return

        case .connected:
            await performConnectedInventoryRefresh(capability: capability)

        case .failed, .idle, .noop:
            await restartSessionForInventory(capability: capability, phase: state.phase)
        }
    }

    internal func performConnectedInventoryRefresh(capability: Capability) async {
        switch capability {
        case .llm:
            guard let entry = llmConnection else {
                logger.debug(
                    "refresh_inventory_missing_connection",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            guard let session = await resolveSession(from: entry) else {
                logger.warning(
                    "refresh_inventory_missing_session",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            await performLlmHandshake(
                session: session,
                snapshot: entry.snapshot
            )

        case .stt:
            guard let entry = sttConnection else {
                logger.debug(
                    "refresh_inventory_missing_connection",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            guard let session = await resolveSession(from: entry) else {
                logger.warning(
                    "refresh_inventory_missing_session",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            await performSttHandshake(
                session: session,
                snapshot: entry.snapshot,
                connectionEntry: entry
            )

        case .tts:
            guard let entry = ttsConnection else {
                logger.debug(
                    "refresh_inventory_missing_connection",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            guard let session = await resolveSession(from: entry) else {
                logger.warning(
                    "refresh_inventory_missing_session",
                    metadata: ["capability": .string(capability.rawValue)]
                )
                return
            }
            await performTtsHandshake(
                session: session,
                snapshot: entry.snapshot,
                connectionEntry: entry
            )
        }
    }

    internal func restartSessionForInventory(capability: Capability, phase: SessionPhase) async {
        logger.info(
            "refresh_inventory_restart",
            metadata: [
                "capability": .string(capability.rawValue),
                "phase": .string(phase.rawValue)
            ]
        )
        do {
            try await ensureSession(for: capability)
        } catch {
            logger.error(
                "refresh_inventory_restart_failed",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "phase": .string(phase.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
