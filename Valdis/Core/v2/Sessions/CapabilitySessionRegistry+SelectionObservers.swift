import Foundation

extension CapabilitySessionRegistry {
    func bootstrapObservers() {
        for capability in Capability.allCases {
            startSelectionObserver(for: capability)
        }

        for capability in Capability.allCases {
            startProviderObserver(for: capability)
        }
    }

    private func startSelectionObserver(for capability: Capability) {
        guard selectionObservationTasks[capability] == nil else {
            logger.error(
                "selection_observer_already_running",
                metadata: ["capability": .string(capability.rawValue)]
            )
            return
        }

        selectionObservationTasks[capability] = Task {
            logger.debug(
                "selection_observer_attaching",
                metadata: ["capability": .string(capability.rawValue)]
            )
            let stream = await storageSelections.observe(capability, true)
            logger.debug(
                "selection_observer_stream_attached",
                metadata: ["capability": .string(capability.rawValue)]
            )
            markSelectionObserverReady(capability)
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
                await handleSelectionRecord(record, capability: capability)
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
        guard providerObservationTasks[capability] == nil else {
            logger.error(
                "provider_observer_already_running",
                metadata: ["capability": .string(capability.rawValue)]
            )
            return
        }

        providerObservationTasks[capability] = Task {
            let stream = await providerInstances.observe(capability, true)
            markProviderObserverReady(capability)
            for await snapshots in stream {
                guard Task.isCancelled == false else { break }
                await handleProviderSnapshots(snapshots, capability: capability)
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
        let current = selectedProvider(for: capability)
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

        setSelectedProvider(snapshot, capability: capability)
        await updateRealtimeBlocks(
            capability: capability,
            provider: snapshot
        )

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
