import Foundation

extension CapabilitySessionRegistry {
    func bootstrapSelectionObservers() async {
        for capability in Capability.allCases {
            startSelectionObserver(for: capability)
        }

        for capability in Capability.allCases {
            startProviderObserver(for: capability)
        }
    }

    private func startSelectionObserver(for capability: Capability) {
        selectionObservationTasks[capability]?.cancel()
        selectionObservationTasks[capability] = Task { [weak self] in
            guard let self else { return }
            logger.debug(
                "selection_observer_attaching",
                metadata: ["capability": .string(capability.rawValue)]
            )
            let stream = await storageSelections.observe(capability, true)
            logger.debug(
                "selection_observer_stream_attached",
                metadata: ["capability": .string(capability.rawValue)]
            )
            await self.markSelectionObserverReady(capability)
            logger.debug(
                "selection_observer_ready",
                metadata: ["capability": .string(capability.rawValue)]
            )
            for await record in stream {
                guard Task.isCancelled == false else { break }
                logger.debug(
                    "selection_observer_record_received",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "instanceId": .string(record?.instanceId.uuidString ?? "nil")
                    ]
                )
                await self.handleSelectionRecord(record, capability: capability)
            }
            logger.debug(
                "selection_observer_finished",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "cancelled": .string(Task.isCancelled.description)
                ]
            )
        }
    }

    private func startProviderObserver(for capability: Capability) {
        providerObservationTasks[capability]?.cancel()
        providerObservationTasks[capability] = Task { [weak self] in
            guard let self else { return }
            let stream = await providerInstances.observe(capability, true)
            await self.markProviderObserverReady(capability)
            for await snapshots in stream {
                guard Task.isCancelled == false else { break }
                await self.handleProviderSnapshots(snapshots, capability: capability)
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

    private func handleProviderSnapshots(
        _ snapshots: [ProviderSnapshot],
        capability: Capability
    ) async {
        providerInventories[capability] = snapshots
        await refreshSelectionFromInventory(
            capability: capability,
            snapshots: snapshots,
            forceNilOnMissing: true
        )
    }

    func refreshSelectionFromInventory(
        capability: Capability,
        snapshots: [ProviderSnapshot],
        forceNilOnMissing: Bool
    ) async {
        let record = selectionRecords[capability] ?? nil

        guard let record else {
            await applySelectionSnapshot(nil, capability: capability)
            return
        }

        if let snapshot = snapshots.first(where: { $0.id == record.instanceId }) {
            await applySelectionSnapshot(snapshot, capability: capability)
            return
        }

        if forceNilOnMissing {
            await applySelectionSnapshot(nil, capability: capability)
        }
    }

    private func applySelectionSnapshot(_ snapshot: ProviderSnapshot?, capability: Capability) async {
        let current = selection.snapshot(for: capability)
        let isSame = current == snapshot
        if isSame {
            logger.debug(
                "provider_snapshot_unchanged",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "providerId": .string(snapshot?.id.uuidString ?? "nil")
                ]
            )
            return
        }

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
