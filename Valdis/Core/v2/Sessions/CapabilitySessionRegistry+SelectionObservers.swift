import Foundation

extension CapabilitySessionRegistry {
    func bootstrapSelectionObservers() async {
        guard let roleSelectionRepo else { return }
        for capability in Capability.allCases {
            startSelectionObserver(for: capability, repo: roleSelectionRepo)
        }
    }

    private func startSelectionObserver(for capability: Capability, repo: RoleSelectionRepo) {
        selectionObservationTasks[capability]?.cancel()
        selectionObservationTasks[capability] = Task { [weak self] in
            guard let self else { return }
            let stream = await repo.observe(capability: capability, replayCurrent: true)
            for await record in stream {
                guard Task.isCancelled == false else { break }
                await self.handleSelectionRecord(record, capability: capability)
            }
        }
    }

    private func handleSelectionRecord(_ record: RoleSelectionRecord?, capability: Capability) async {
        do {
            try await applySelectionRecord(record, capability: capability)
        } catch {
            logger.error(
                "selection_apply_failed",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func updateProviderObserver(for capability: Capability, selectionRecord: RoleSelectionRecord?) {
        providerObservationTasks[capability]?.cancel()
        providerObservationTasks.removeValue(forKey: capability)

        guard
            let providerInstanceRepo,
            let selectionRecord,
            selectionRecord.instanceId != IdGenerator.null
        else { return }

        providerObservationTasks[capability] = Task { [weak self] in
            guard let self else { return }
            let stream = await providerInstanceRepo.observe(
                instanceId: selectionRecord.instanceId,
                replayCurrent: true
            )
            for await snapshot in stream {
                guard Task.isCancelled == false else { break }
                await self.handleProviderSnapshot(
                    snapshot,
                    expectedSelection: selectionRecord,
                    capability: capability
                )
            }
        }
    }

    private func handleProviderSnapshot(
        _ snapshot: ProviderSnapshot?,
        expectedSelection: RoleSelectionRecord,
        capability: Capability
    ) async {
        guard selectionRecords[capability] == expectedSelection else { return }
        switch capability {
        case .llm:
            selection.llm = snapshot
        case .stt:
            selection.stt = snapshot
        case .tts:
            selection.tts = snapshot
        }

        do {
            try await ensureSession(for: capability)
        } catch {
            logger.error(
                "provider_snapshot_apply_failed",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}
