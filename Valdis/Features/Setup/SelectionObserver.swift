import ComposableArchitecture
import Foundation

enum SelectionObserver {
    static func observeSession<Action, ID>(
        capability: Capability,
        capabilitySessions: CapabilitySessionsClient,
        cancelID: ID,
        action: @escaping @Sendable (SessionState) -> Action
    ) -> Effect<Action> where ID: Hashable & Sendable {
        .run { send in
            let stream = capabilitySessions.observe(capability)
            for await state in stream {
                await send(action(state))
            }
        }
        .cancellable(id: cancelID, cancelInFlight: true)
    }

    static func observeSelection<Params, Action, ID>(
        capability: Capability,
        setupSelection: SetupSelectionClient,
        cancelID: ID,
        makeSnapshot: @escaping @Sendable (RoleSelectionRecord) -> RoleSelectionSnapshot<Params>,
        action: @escaping @Sendable (ProviderSnapshot?, RoleSelectionSnapshot<Params>?) -> Action
    ) -> Effect<Action>
    where Params: Codable & Equatable & Sendable, ID: Hashable & Sendable {
        .run { send in
            let stream = await setupSelection.observe(capability)
            var providerTask: Task<Void, Never>?
            for await record in stream {
                providerTask?.cancel()
                guard let record else {
                    await send(action(nil, nil))
                    continue
                }

                let snapshot = makeSnapshot(record)
                providerTask = Task {
                    let provider = await setupSelection.providerSnapshot(record.instanceId)
                    guard Task.isCancelled == false else { return }
                    await send(action(provider, snapshot))
                }
            }
            providerTask?.cancel()
        }
        .cancellable(id: cancelID, cancelInFlight: true)
    }
}
