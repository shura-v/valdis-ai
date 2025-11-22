import ComposableArchitecture
import Foundation

actor SetupAggregator {
    struct Snapshot: Equatable, Sendable {
        var channels: [SetupHealthCheckKind: CapabilityChannels]
    }

    struct CapabilityChannels: Equatable, Sendable {
        var kind: SetupHealthCheckKind
        var session: SessionState?
        var resourceID: String?
        var resource: ChannelStatus
        var params: ChannelStatus
    }

    enum ChannelStatus: Equatable, Sendable {
        case notApplicable
        case ok
        case missing(String)
        case unavailable(String)
    }

    private let setupSessions: SetupSessionsClient
    private let capabilityStore: StoreOf<CapabilityStore>
    private let capabilityEvents: CapabilityEvents

    private var sessionTasks: [SetupHealthCheckKind: Task<Void, Never>] = [:]
    private var eventsTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
    private var cachedSnapshot: Snapshot
    private var channels: [SetupHealthCheckKind: CapabilityChannels]
    private var sessionStates: [SetupHealthCheckKind: SessionState?] = [:]
    private var activationCount = 0

    init(
        setupSessions: SetupSessionsClient,
        capabilityStore: StoreOf<CapabilityStore>,
        capabilityEvents: CapabilityEvents
    ) {
        self.setupSessions = setupSessions
        self.capabilityStore = capabilityStore
        self.capabilityEvents = capabilityEvents

        self.channels = [:]
        self.cachedSnapshot = Snapshot(channels: [:])
    }

    func start() {
        activationCount += 1
        guard activationCount == 1 else { return }
        startTasksIfNeeded()
    }

    func stop() {
        guard activationCount > 0 else { return }
        activationCount -= 1
        guard activationCount == 0 else { return }
        stopAllTasks()
    }

    func currentSnapshot() -> Snapshot {
        cachedSnapshot
    }

    func subscribe() -> AsyncStream<Snapshot> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
            continuation.yield(cachedSnapshot)
        }
    }
}

private extension SetupAggregator {
    func startTasksIfNeeded() {
        guard sessionTasks.isEmpty else { return }

        for kind in SetupHealthCheckKind.allCases {
            sessionTasks[kind] = Task { [weak self] in
                guard let self else { return }
                let capability = kind.capability
                for await session in self.setupSessions.observe(capability) {
                    await self.didUpdateSession(session, for: kind)
                }
            }
        }

        if eventsTask == nil {
            eventsTask = Task { [weak self] in
                guard let self else { return }
                let stream = self.capabilityEvents.subscribe()
                for await event in stream {
                    await self.didReceive(event: event)
                }
            }
        }

        Task { [weak self] in
            guard let self else { return }
            for kind in SetupHealthCheckKind.allCases {
                await self.refresh(kind: kind)
            }
        }
    }

    func stopAllTasks() {
        for task in sessionTasks.values {
            task.cancel()
        }
        sessionTasks.removeAll()

        eventsTask?.cancel()
        eventsTask = nil

        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }
    func didUpdateSession(_ session: SessionState, for kind: SetupHealthCheckKind) async {
        sessionStates[kind] = session
        await refresh(kind: kind)
    }

    func didReceive(event: CapabilityEvent) async {
        switch event {
        case let .roleSelectionUpdated(capability),
             let .installableUpdated(capability):
            let kind = SetupHealthCheckKind(capability: capability)
            await refresh(kind: kind)
        }
    }

    func refresh(kind: SetupHealthCheckKind) async {
        let capability = kind.capability
        let session: SessionState?
        if let cached = sessionStates[kind] {
            session = cached
        } else {
            session = await setupSessions.current(capability)
        }
        sessionStates[kind] = session
        let entry = await entry(for: capability)
        let updatedChannels = Self.makeChannels(
            for: kind,
            session: session,
            entry: entry
        )
        channels[kind] = updatedChannels
        cachedSnapshot = Snapshot(channels: channels)
        for continuation in continuations.values {
            continuation.yield(cachedSnapshot)
        }
    }

    func entry(for capability: Capability) async -> CapabilityStore.State.Entry {
        await MainActor.run {
            capabilityStore.withState { $0.entry(for: capability) }
        }
    }

    func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    static func makeChannels(
        for kind: SetupHealthCheckKind,
        session: SessionState?,
        entry: CapabilityStore.State.Entry
    ) -> CapabilityChannels {
        let selection = entry.selection
        let inventory = session?.inventory ?? []
        let requiresResource = kind.requiresResource(provider: session?.provider)
        let resourceDescription = kind.resourceDescription
        let resourceIssue = kind.resourceIssue(
            selection: selection,
            inventory: inventory,
            requiresResource: requiresResource,
            resourceDescription: resourceDescription
        )
        let resourceStatus = channelStatus(from: resourceIssue)
        let paramsStatus = paramsStatus(for: kind, selection: selection, inventory: inventory)
        let resourceID = selection?.resourceID.nonEmpty

        return CapabilityChannels(
            kind: kind,
            session: session,
            resourceID: resourceID,
            resource: resourceStatus,
            params: paramsStatus
        )
    }

    static func channelStatus(from issue: String?) -> ChannelStatus {
        guard let issue else { return .ok }
        if issue.contains("unavailable") {
            return .unavailable(issue)
        }
        return .missing(issue)
    }

    static func paramsStatus(
        for kind: SetupHealthCheckKind,
        selection: RoleSelectionRecord?,
        inventory: [CapabilityInventoryItem]
    ) -> ChannelStatus {
        guard kind == .tts else { return .notApplicable }
        guard
            let params = TTSParams.from(data: selection?.paramsJSON),
            let voiceID = params.voiceID?.nonEmpty
        else {
            return .missing("Voice not selected")
        }
        if inventory.isEmpty == false,
           inventory.contains(where: { $0.id == voiceID }) == false {
            return .unavailable("Voice unavailable")
        }
        return .ok
    }
}

extension SetupAggregator.CapabilityChannels {
    var issueMessage: String? {
        resource.issueMessage ?? params.issueMessage
    }
}

extension SetupAggregator.ChannelStatus {
    var issueMessage: String? {
        switch self {
        case .notApplicable, .ok:
            return nil
        case let .missing(message),
             let .unavailable(message):
            return message
        }
    }
}
