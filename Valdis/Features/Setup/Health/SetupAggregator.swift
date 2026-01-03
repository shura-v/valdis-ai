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
        case languageMismatch(String)
    }

    private let capabilitySessions: CapabilitySessionsClient
    private let capabilityStore: StoreOf<CapabilityStore>
    private let capabilityEvents: CapabilityEvents
    private let installables: StorageInstallablesClient
    private let languageSource: LanguageSource

    private var sessionTasks: [SetupHealthCheckKind: Task<Void, Never>] = [:]
    private var eventsTask: Task<Void, Never>?
    private var languageTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
    private var cachedSnapshot: Snapshot
    private var channels: [SetupHealthCheckKind: CapabilityChannels]
    private var sessionStates: [SetupHealthCheckKind: SessionState?] = [:]
    private var languageCode: String?
    private var activationCount = 0

    init(
        capabilitySessions: CapabilitySessionsClient,
        capabilityStore: StoreOf<CapabilityStore>,
        capabilityEvents: CapabilityEvents,
        installables: StorageInstallablesClient,
        languageSource: LanguageSource
    ) {
        self.capabilitySessions = capabilitySessions
        self.capabilityStore = capabilityStore
        self.capabilityEvents = capabilityEvents
        self.installables = installables
        self.languageSource = languageSource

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
        guard sessionTasks.isEmpty else {
            if languageTask == nil {
                startLanguageTask()
            }
            return
        }

        for kind in SetupHealthCheckKind.allCases {
            sessionTasks[kind] = Task { [weak self] in
                guard let self else { return }
                let capability = kind.capability
                for await session in self.capabilitySessions.observe(capability) {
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

        startLanguageTask()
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

        languageTask?.cancel()
        languageTask = nil
    }

    func startLanguageTask() {
        guard languageTask == nil else { return }
        languageTask = Task { [weak self] in
            guard let self else { return }
            await self.observeLanguageChanges()
        }
    }

    func observeLanguageChanges() async {
        let initial = await languageSource.current()
        await updateLanguage(initial)
        let stream = languageSource.updates()
        for await code in stream {
            guard Task.isCancelled == false else { break }
            await updateLanguage(code)
        }
    }

    func updateLanguage(_ code: String?) async {
        let normalized = code?.nonEmpty
        guard languageCode != normalized else { return }
        languageCode = normalized
        await refresh(kind: .stt)
        await refresh(kind: .tts)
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
            session = await capabilitySessions.current(capability)
        }
        sessionStates[kind] = session
        let entry = await entry(for: capability)
        let updatedChannels = await Self.makeChannels(
            for: kind,
            session: session,
            entry: entry,
            languageCode: languageCode,
            installables: installables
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
        entry: CapabilityStore.State.Entry,
        languageCode: String?,
        installables: StorageInstallablesClient
    ) async -> CapabilityChannels {
        let normalizedLanguage = languageCode?.nonEmpty
        let computation: ChannelComputation
        switch kind {
        case .llm:
            computation = deriveLLMStatus(entry: entry, session: session)
        case .stt:
            computation = await deriveSTTStatus(
                entry: entry,
                session: session,
                languageCode: normalizedLanguage,
                installables: installables
            )
        case .tts:
            computation = deriveTTSStatus(
                entry: entry,
                session: session,
                languageCode: normalizedLanguage
            )
        }

        return CapabilityChannels(
            kind: kind,
            session: session,
            resourceID: computation.resourceID,
            resource: computation.status,
            params: .notApplicable
        )
    }

    private typealias ChannelComputation = (status: ChannelStatus, resourceID: String?)

    private static func deriveLLMStatus(
        entry: CapabilityStore.State.Entry,
        session: SessionState?
    ) -> ChannelComputation {
        guard let selection = entry.selection else {
            return (.missing("Model not selected"), nil)
        }
        guard let resourceID = selection.resourceID.nonEmpty else {
            return (.missing("Model not selected"), nil)
        }
        guard entry.provider != nil else {
            return (.missing("Provider unavailable"), resourceID)
        }
        if let session, session.phase == .failed {
            let message = session.failure?.displayMessage ?? "Session failed"
            return (.unavailable(message), resourceID)
        }
        guard let session else {
            return (.ok, resourceID)
        }
        if let sessionProvider = session.provider,
           sessionProvider.id != selection.instanceId {
            return (.unavailable("Session mismatch"), resourceID)
        }
        guard session.phase == .connected else {
            return (.ok, resourceID)
        }
        guard session.provider?.id == selection.instanceId else {
            return (.unavailable("Session mismatch"), resourceID)
        }
        guard inventoryContains(
            capability: .llm,
            resourceID: resourceID,
            in: session.inventory
        ) else {
            return (.missing("Model unavailable"), resourceID)
        }
        return (.ok, resourceID)
    }

    private static func deriveSTTStatus(
        entry: CapabilityStore.State.Entry,
        session: SessionState?,
        languageCode: String?,
        installables: StorageInstallablesClient
    ) async -> ChannelComputation {
        guard let selection = entry.selection else {
            return (.missing("Transcription model not selected"), nil)
        }
        guard let resourceID = selection.resourceID.nonEmpty else {
            return (.missing("Transcription model not selected"), nil)
        }
        guard let provider = entry.provider else {
            return (.missing("Provider unavailable"), resourceID)
        }
        if let session, session.phase == .failed {
            let message = session.failure?.displayMessage ?? "Session failed"
            return (.unavailable(message), resourceID)
        }
        guard let session else {
            return (.ok, resourceID)
        }
        if let sessionProvider = session.provider,
           sessionProvider.id != selection.instanceId {
            return (.unavailable("Session mismatch"), resourceID)
        }
        guard session.phase == .connected else {
            return (.ok, resourceID)
        }
        guard session.provider?.id == selection.instanceId else {
            return (.unavailable("Session mismatch"), resourceID)
        }
        guard inventoryContains(
            capability: .stt,
            resourceID: resourceID,
            in: session.inventory
        ) else {
            return (.missing("Transcription model unavailable"), resourceID)
        }
        if let mismatch = languageMismatchStatus(
            languageCode: languageCode,
            supportedLanguages: session.supportedLanguages,
            format: { "\($0.uppercased()) is not supported for speech recognition" }
        ) {
            return (mismatch, resourceID)
        }
        let installed = await hasInstalledSTTModel(
            installables: installables,
            providerKind: provider.kind,
            resourceID: resourceID
        )
        if installed == false {
            return (.missing("Model not installed"), resourceID)
        }
        return (.ok, resourceID)
    }

    private static func deriveTTSStatus(
        entry: CapabilityStore.State.Entry,
        session: SessionState?,
        languageCode: String?
    ) -> ChannelComputation {
        guard let selection = entry.selection else {
            return (.missing("Voice not selected"), nil)
        }
        let params = TTSParams.from(data: selection.paramsJSON)
        let voiceID = params?.voiceID?.nonEmpty ?? selection.resourceID.nonEmpty
        guard let resolvedVoiceID = voiceID else {
            return (.missing("Voice not selected"), nil)
        }
        guard entry.provider != nil else {
            return (.missing("Provider unavailable"), resolvedVoiceID)
        }
        if let session, session.phase == .failed {
            let message = session.failure?.displayMessage ?? "Session failed"
            return (.unavailable(message), resolvedVoiceID)
        }
        guard let session else {
            return (.ok, resolvedVoiceID)
        }
        if let sessionProvider = session.provider,
           sessionProvider.id != selection.instanceId {
            return (.unavailable("Session mismatch"), resolvedVoiceID)
        }
        guard session.phase == .connected else {
            return (.ok, resolvedVoiceID)
        }
        guard session.provider?.id == selection.instanceId else {
            return (.unavailable("Session mismatch"), resolvedVoiceID)
        }
        guard let voice = voice(withID: resolvedVoiceID, in: session.inventory) else {
            return (.missing("Voice unavailable"), resolvedVoiceID)
        }
        if let mismatch = languageMismatchStatus(
            languageCode: languageCode,
            supportedLanguages: session.supportedLanguages,
            format: { "\($0.uppercased()) is not supported for text-to-speech" }
        ) {
            return (mismatch, resolvedVoiceID)
        }
        if let languageCode,
           baseLanguage(voice.language) != baseLanguage(languageCode) {
            return (
                .languageMismatch("Voice language \(voice.language) does not match \(languageCode)"),
                resolvedVoiceID
            )
        }
        return (.ok, resolvedVoiceID)
    }

    private static func languageMismatchStatus(
        languageCode: String?,
        supportedLanguages: [String]?,
        format: (String) -> String
    ) -> ChannelStatus? {
        guard let languageCode, languageCode.isEmpty == false else { return nil }
        guard let supportedLanguages else { return nil }
        let normalized = baseLanguage(languageCode)
        guard supportedLanguages.contains(normalized) == false else { return nil }
        return .languageMismatch(format(languageCode))
    }

    private static func hasInstalledSTTModel(
        installables: StorageInstallablesClient,
        providerKind: ProviderKind,
        resourceID: String
    ) async -> Bool {
        guard
            let url = await installables.localURL(.stt, providerKind, resourceID),
            url.size() > 0
        else {
            return false
        }
        return true
    }

    private static func baseLanguage(_ code: String) -> String {
        let lowered = code.lowercased()
        if let dash = lowered.firstIndex(of: "-") {
            return String(lowered[..<dash])
        }
        return lowered
    }

    private static func inventoryContains(
        capability: Capability,
        resourceID: String,
        in inventory: [CapabilityInventoryItem]
    ) -> Bool {
        inventory.contains { item in
            item.capability == capability && item.id == resourceID
        }
    }

    private static func voice(
        withID id: String,
        in inventory: [CapabilityInventoryItem]
    ) -> TTSVoice? {
        inventory.compactMap(\.voice).first(where: { $0.id == id })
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
             let .unavailable(message),
             let .languageMismatch(message):
            return message
        }
    }
}

extension SetupAggregator {
    struct LanguageSource: Sendable {
        var current: @Sendable () async -> String?
        var updates: @Sendable () -> AsyncStream<String?>
    }
}
