import ComposableArchitecture
import Foundation

@Reducer
struct CapabilityStore {
    @ObservableState
    struct State: Equatable {
        struct Entry: Equatable {
            var selection: RoleSelectionRecord?
            var provider: ProviderSnapshot?
            var providers: [ProviderSnapshot] = []

            mutating func updateActiveProvider() {
                guard let selectionId = selection?.instanceId else {
                    provider = nil
                    return
                }
                provider = providers.first(where: { $0.id == selectionId })
            }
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
            entry.updateActiveProvider()
            entries[capability] = entry
        }

        mutating func setProviders(_ providers: [ProviderSnapshot], for capability: Capability) {
            var entry = entry(for: capability)
            entry.providers = providers
            entry.updateActiveProvider()
            entries[capability] = entry
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case _selectionChanged(Capability, RoleSelectionRecord?)
        case _providersChanged(Capability, [ProviderSnapshot])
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
        case providers(Capability)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.isObserving == false else {
                    return .none
                }
                state.isObserving = true
                return .merge(
                    observeAllCapabilities(),
                    observeAllProviders()
                )

            case let ._selectionChanged(capability, record):
                state.setSelection(record, for: capability)
                return .none

            case let ._providersChanged(capability, providers):
                state.setProviders(providers, for: capability)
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

    func observeAllProviders() -> Effect<Action> {
        .merge(
            Capability.allCases.map(observeProviders)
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

    func observeProviders(
        _ capability: Capability
    ) -> Effect<Action> {
        .run { [providerInstanceRepo] send in
            let stream = await providerInstanceRepo.observe(capability: capability, replayCurrent: true)
            for await snapshots in stream {
                guard Task.isCancelled == false else { break }
                let sorted = snapshots.sorted {
                    $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                }
                await send(._providersChanged(capability, sorted))
            }
        }
        .cancellable(id: CancelID.providers(capability), cancelInFlight: true)
    }
}
