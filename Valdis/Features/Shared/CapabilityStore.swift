import ComposableArchitecture
import Foundation

@Reducer
struct CapabilityStore {
    @ObservableState
    struct State: Equatable {
        struct Entry: Equatable {
            var selection: RoleSelectionRecord?
            var provider: ProviderSnapshot?
        }

        var entries: [Capability: Entry]
        var isObserving = false

        init(entries: [Capability: Entry] = [:]) {
            var defaults: [Capability: Entry] = [:]
            for capability in Capability.allCases {
                defaults[capability] = entries[capability] ?? Entry()
            }
            self.entries = defaults
        }

        func entry(for capability: Capability) -> Entry {
            entries[capability] ?? Entry()
        }

        mutating func setSelection(_ selection: RoleSelectionRecord?, for capability: Capability) {
            var entry = entry(for: capability)
            let previousInstanceId = entry.selection?.instanceId
            entry.selection = selection
            if selection == nil || selection?.instanceId != previousInstanceId {
                entry.provider = nil
            }
            entries[capability] = entry
        }

        mutating func setProvider(_ provider: ProviderSnapshot?, for capability: Capability) {
            var entry = entry(for: capability)
            entry.provider = provider
            entries[capability] = entry
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case _selectionChanged(Capability, RoleSelectionRecord?)
        case _providerChanged(Capability, RoleSelectionRecord?, ProviderSnapshot?)
    }

    private let roleSelectionRepo: RoleSelectionRepo
    private let providerInstanceRepo: ProviderInstanceRepo

    init(
        roleSelectionRepo: RoleSelectionRepo,
        providerInstanceRepo: ProviderInstanceRepo
    ) {
        self.roleSelectionRepo = roleSelectionRepo
        self.providerInstanceRepo = providerInstanceRepo
    }

    private enum CancelID: Hashable {
        case selection(Capability)
        case provider(Capability)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.isObserving == false else {
                    return .none
                }
                state.isObserving = true
                return observeAllCapabilities()

            case let ._selectionChanged(capability, record):
                state.setSelection(record, for: capability)
                guard let record else {
                    return .cancel(id: CancelID.provider(capability))
                }
                return observeProvider(for: capability, selection: record)

            case let ._providerChanged(capability, selection, provider):
                guard state.entry(for: capability).selection == selection else {
                    return .none
                }
                state.setProvider(provider, for: capability)
                return .none
            }
        }
    }
}

private extension CapabilityStore {
    func observeAllCapabilities() -> Effect<Action> {
        .merge(
            Capability.allCases.map(observeSelection)
        )
    }

    func observeSelection(_ capability: Capability) -> Effect<Action> {
        .run { [roleSelectionRepo] send in
            let stream = await roleSelectionRepo.observe(capability: capability, replayCurrent: true)
            for await record in stream {
                guard Task.isCancelled == false else { break }
                await send(._selectionChanged(capability, record))
            }
        }
        .cancellable(id: CancelID.selection(capability), cancelInFlight: true)
    }

    func observeProvider(
        for capability: Capability,
        selection: RoleSelectionRecord
    ) -> Effect<Action> {
        .run { [providerInstanceRepo] send in
            let stream = await providerInstanceRepo.observe(instanceId: selection.instanceId, replayCurrent: true)
            for await snapshot in stream {
                guard Task.isCancelled == false else { break }
                await send(._providerChanged(capability, selection, snapshot))
            }
        }
        .cancellable(id: CancelID.provider(capability), cancelInFlight: true)
    }
}
