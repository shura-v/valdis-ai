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
            var installables: [InstallableResourceSnapshot] = []

            mutating func updateActiveProvider() {
                guard let selectionId = selection?.instanceId else {
                    provider = nil
                    return
                }
                provider = providers.first(where: { $0.id == selectionId })
            }

            mutating func setInstallables(_ installables: [InstallableResourceSnapshot]) {
                self.installables = installables.sorted {
                    if $0.providerKind == $1.providerKind {
                        return $0.resourceID.localizedCaseInsensitiveCompare($1.resourceID) == .orderedAscending
                    }
                    return $0.providerKind.rawValue.localizedCaseInsensitiveCompare($1.providerKind.rawValue) == .orderedAscending
                }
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

        mutating func setInstallables(
            _ installables: [InstallableResourceSnapshot],
            for capability: Capability
        ) {
            var entry = entry(for: capability)
            entry.setInstallables(installables)
            entries[capability] = entry
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case _selectionChanged(Capability, RoleSelectionRecord?)
        case _providersChanged(Capability, [ProviderSnapshot])
        case _installablesChanged(Capability, [InstallableResourceSnapshot])
    }

    @Dependency(\.capabilityEvents) private var capabilityEvents

    private let roleSelectionRepo: RoleSelectionRepo
    private let providerInstanceRepo: ProviderInstanceRepo
    private let installableResourceRepo: InstallableResourceRepo

    init(
        roleSelectionRepo: RoleSelectionRepo,
        providerInstanceRepo: ProviderInstanceRepo,
        installableResourceRepo: InstallableResourceRepo
    ) {
        self.roleSelectionRepo = roleSelectionRepo
        self.providerInstanceRepo = providerInstanceRepo
        self.installableResourceRepo = installableResourceRepo
    }

    private enum CancelID: Hashable {
        case selection(Capability)
        case providers(Capability)
        case installables(Capability)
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
                    observeAllProviders(),
                    observeAllInstallables()
                )

            case let ._selectionChanged(capability, record):
                state.setSelection(record, for: capability)
                return .run { [capabilityEvents] _ in
                    capabilityEvents.emit(.roleSelectionUpdated(capability))
                }

            case let ._providersChanged(capability, providers):
                state.setProviders(providers, for: capability)
                return .none

            case let ._installablesChanged(capability, installables):
                state.setInstallables(installables, for: capability)
                return .run { [capabilityEvents] _ in
                    capabilityEvents.emit(.installableUpdated(capability))
                }
            }
        }
    }
}

extension CapabilityStore.State {
    func selection(for capability: Capability) -> RoleSelectionRecord? {
        entry(for: capability).selection
    }

    func installables(for capability: Capability) -> [InstallableResourceSnapshot] {
        entry(for: capability).installables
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

    func observeAllInstallables() -> Effect<Action> {
        .merge(
            Capability.allCases.map(observeInstallables)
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
                    if capability == .llm {
                        if $0.kind == .serverBacked, $1.kind != .serverBacked {
                            return true
                        }
                        if $0.kind != .serverBacked, $1.kind == .serverBacked {
                            return false
                        }
                    }

                    let nameOrder = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
                    if nameOrder != .orderedSame {
                        return nameOrder == .orderedAscending
                    }
                    return $0.id.uuidString < $1.id.uuidString
                }
                await send(._providersChanged(capability, sorted))
            }
        }
        .cancellable(id: CancelID.providers(capability), cancelInFlight: true)
    }

    func observeInstallables(
        _ capability: Capability
    ) -> Effect<Action> {
        .run { [installableResourceRepo] send in
            let stream = await installableResourceRepo.observe(
                capability: capability,
                replayCurrent: true
            )
            for await snapshots in stream {
                guard Task.isCancelled == false else { break }
                await send(._installablesChanged(capability, snapshots))
            }
        }
        .cancellable(id: CancelID.installables(capability), cancelInFlight: true)
    }
}
