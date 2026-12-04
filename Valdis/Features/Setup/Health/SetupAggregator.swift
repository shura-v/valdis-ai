import ComposableArchitecture
import Foundation
import TTSKit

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
    private let serverInferenceSettingsSource: ServerInferenceSettingsSource

    private var sessionTasks: [SetupHealthCheckKind: Task<Void, Never>] = [:]
    private var eventsTask: Task<Void, Never>?
    private var languageTask: Task<Void, Never>?
    private var serverInferenceSettingsTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
    private var cachedSnapshot: Snapshot
    private var channels: [SetupHealthCheckKind: CapabilityChannels]
    private var sessionStates: [SetupHealthCheckKind: SessionState] = [:]
    private var refreshGenerations: [SetupHealthCheckKind: UInt64] = [:]
    private var pendingSttHealthRefresh = false
    private var languageCode: String?
    private var useServerInferenceSettingsForServerBacked = true

    init(
        capabilitySessions: CapabilitySessionsClient,
        capabilityStore: StoreOf<CapabilityStore>,
        capabilityEvents: CapabilityEvents,
        installables: StorageInstallablesClient,
        languageSource: LanguageSource,
        serverInferenceSettingsSource: ServerInferenceSettingsSource
    ) {
        self.capabilitySessions = capabilitySessions
        self.capabilityStore = capabilityStore
        self.capabilityEvents = capabilityEvents
        self.installables = installables
        self.languageSource = languageSource
        self.serverInferenceSettingsSource = serverInferenceSettingsSource

        self.channels = [:]
        self.cachedSnapshot = Snapshot(channels: [:])

        Task { [weak self] in
            await self?.startTasksIfNeeded()
        }
    }

    func start() async {
        await startTasksIfNeeded()
    }

    func stop() {}

    func currentSnapshot() -> Snapshot {
        cachedSnapshot
    }

    func subscribe() -> AsyncStream<Snapshot> {
        Task { [weak self] in
            guard let self else { return }
            await startTasksIfNeeded()
            for kind in SetupHealthCheckKind.allCases {
                await refresh(kind: kind)
            }
        }
        return AsyncStream { continuation in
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
    func startTasksIfNeeded() async {
        guard sessionTasks.isEmpty else {
            if languageTask == nil {
                startLanguageTask()
            }
            if serverInferenceSettingsTask == nil {
                startServerInferenceSettingsTask()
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

        for kind in SetupHealthCheckKind.allCases {
            await refresh(kind: kind)
        }

        startLanguageTask()
        startServerInferenceSettingsTask()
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

        serverInferenceSettingsTask?.cancel()
        serverInferenceSettingsTask = nil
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
        for kind in SetupHealthCheckKind.allCases {
            sessionStates[kind] = nil
            _ = nextGeneration(for: kind)
        }
        await refresh(kind: .llm)
        await refresh(kind: .stt)
        await refresh(kind: .tts)
    }

    func startServerInferenceSettingsTask() {
        guard serverInferenceSettingsTask == nil else { return }
        serverInferenceSettingsTask = Task { [weak self] in
            guard let self else { return }
            await self.observeServerInferenceSettingsChanges()
        }
    }

    func observeServerInferenceSettingsChanges() async {
        let initial = await serverInferenceSettingsSource.current()
        await updateServerInferenceSettings(initial)
        let stream = serverInferenceSettingsSource.updates()
        for await isEnabled in stream {
            guard Task.isCancelled == false else { break }
            await updateServerInferenceSettings(isEnabled)
        }
    }

    func updateServerInferenceSettings(_ isEnabled: Bool) async {
        guard useServerInferenceSettingsForServerBacked != isEnabled else { return }
        useServerInferenceSettingsForServerBacked = isEnabled
        await refresh(kind: .llm)
    }
    func didUpdateSession(_ session: SessionState, for kind: SetupHealthCheckKind) async {
        sessionStates[kind] = session
        await refresh(kind: kind)
    }

    func didReceive(event: CapabilityEvent) async {
        switch event {
        case let .roleSelectionUpdated(capability):
            let kind = SetupHealthCheckKind(capability: capability)
            await refresh(kind: kind)

        case let .installableUpdated(capability):
            let kind = SetupHealthCheckKind(capability: capability)
            if capability == .stt {
                pendingSttHealthRefresh = true
            }
            await refresh(
                kind: kind,
                refreshSelectedResourceHealth: capability == .stt
            )
        }
    }

    private func nextGeneration(for kind: SetupHealthCheckKind) -> UInt64 {
        let next = (refreshGenerations[kind] ?? 0) &+ 1
        refreshGenerations[kind] = next
        return next
    }

    func refresh(
        kind: SetupHealthCheckKind,
        refreshSelectedResourceHealth: Bool = false
    ) async {
        let generation = nextGeneration(for: kind)
        let capability = kind.capability
        var session: SessionState?
        if let cached = sessionStates[kind] {
            session = cached
        } else {
            let fetched = await capabilitySessions.current(capability)
            guard refreshGenerations[kind] == generation else { return }
            session = fetched
            sessionStates[kind] = fetched
        }
        let entry = await entry(for: capability)
        guard refreshGenerations[kind] == generation else { return }
        let shouldRefreshSttHealth = kind == .stt && (refreshSelectedResourceHealth || pendingSttHealthRefresh)
        if shouldRefreshSttHealth {
            if session?.provider?.id == entry.selection?.instanceId,
               let resourceID = entry.selection?.resourceID.nonEmpty {
                do {
                    let health = try await capabilitySessions.withSttSessionValue { session, _ in
                        try await session.health(resourceID: resourceID)
                    }
                    guard refreshGenerations[kind] == generation else { return }
                    pendingSttHealthRefresh = false
                    var updatedSession = session
                    updatedSession?.selectedResourceHealth = health
                    session = updatedSession
                    sessionStates[kind] = updatedSession
                } catch {
                    guard refreshGenerations[kind] == generation else { return }
                    pendingSttHealthRefresh = false
                    var updatedSession = session
                    let appError = AppError.from(error)
                    updatedSession?.selectedResourceHealth = nil
                    updatedSession?.phase = .failed
                    updatedSession?.failure = SessionFailure(
                        reason: nil,
                        message: nil,
                        occurredAt: .now,
                        appError: appError
                    )
                    session = updatedSession
                    sessionStates[kind] = updatedSession
                }
            } else {
                pendingSttHealthRefresh = false
            }
        }
        let updatedChannels = await Self.makeChannels(
            for: kind,
            session: session,
            entry: entry,
            languageCode: languageCode,
            installables: installables,
            useServerInferenceSettingsForServerBacked: useServerInferenceSettingsForServerBacked
        )
        guard refreshGenerations[kind] == generation else { return }
        channels[kind] = updatedChannels
        cachedSnapshot = Snapshot(channels: channels)
        for continuation in continuations.values {
            continuation.yield(cachedSnapshot)
        }
    }

    func entry(for capability: Capability) async -> CapabilityStore.State.Entry {
        await MainActor.run {
            capabilityStore.state.entry(for: capability)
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
        installables: StorageInstallablesClient,
        useServerInferenceSettingsForServerBacked: Bool
    ) async -> CapabilityChannels {
        let normalizedLanguage = languageCode?.nonEmpty
        let computation: ChannelComputation
        switch kind {
        case .llm:
            computation = deriveLLMStatus(
                entry: entry,
                session: session,
                useServerInferenceSettingsForServerBacked: useServerInferenceSettingsForServerBacked
            )
        case .stt:
            computation = deriveSTTStatus(
                entry: entry,
                session: session,
                languageCode: normalizedLanguage
            )
        case .tts:
            computation = await deriveTTSStatus(
                entry: entry,
                session: session,
                languageCode: normalizedLanguage,
                installables: installables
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
        session: SessionState?,
        useServerInferenceSettingsForServerBacked: Bool
    ) -> ChannelComputation {
        guard let selection = entry.selection else {
            return (.missing("Model not selected"), nil)
        }

        if entry.provider?.kind == .serverBacked,
           useServerInferenceSettingsForServerBacked {
            guard entry.provider != nil else {
                return (.missing("Provider unavailable"), nil)
            }
            if let session, session.phase == .failed {
                let message = session.failure?.displayMessage ?? "Session failed"
                return (.unavailable(message), nil)
            }
            return (.ok, nil)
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
        languageCode: String?
    ) -> ChannelComputation {
        guard let selection = entry.selection else {
            return (.missing("Transcription model not selected"), nil)
        }
        guard let resourceID = selection.resourceID.nonEmpty else {
            return (.missing("Transcription model not selected"), nil)
        }
        guard entry.provider != nil else {
            return (.missing("Provider unavailable"), resourceID)
        }
        guard let session else {
            return (.ok, resourceID)
        }
        if let sessionProvider = session.provider,
           sessionProvider.id != selection.instanceId {
            return (.unavailable("Session mismatch"), resourceID)
        }
        switch session.selectedResourceHealth {
        case .ready:
            if let mismatch = languageMismatchStatus(
                languageCode: languageCode,
                supportedLanguages: session.supportedLanguages,
                normalizedCode: {
                    AppLanguage.normalizedSettingsLanguageIdentifier($0) ?? $0.lowercased()
                },
                format: { "\($0.uppercased()) is not supported for speech recognition" }
            ) {
                return (mismatch, resourceID)
            }
            return (.ok, resourceID)

        case .requiresProvisioning:
            return (.missing("STT model not installed."), resourceID)

        case .unavailable:
            return (.missing("Transcription model unavailable."), resourceID)

        case nil:
            if session.phase == .failed {
                let message = session.failure?.displayMessage ?? "Session failed"
                return (.unavailable(message), resourceID)
            }
            return (.ok, resourceID)
        }
    }

    private static func deriveTTSStatus(
        entry: CapabilityStore.State.Entry,
        session: SessionState?,
        languageCode: String?,
        installables: StorageInstallablesClient
    ) async -> ChannelComputation {
        guard let selection = entry.selection else {
            return (.missing("Voice not selected"), nil)
        }
        let params = TTSParams.from(data: selection.paramsJSON)
        let selectedResourceID = selection.resourceID.nonEmpty
        let resolvedVoiceID = params?.voiceID?.nonEmpty ?? selectedResourceID
        guard let resolvedVoiceID else {
            return (.missing("Voice not selected"), nil)
        }
        guard let provider = entry.provider else {
            return (.missing("Provider unavailable"), resolvedVoiceID)
        }
        let healthResourceID = provider.kind == .ttsKit ? selectedResourceID ?? resolvedVoiceID : resolvedVoiceID
        if let session, session.phase == .failed {
            let message = session.failure?.displayMessage ?? "Session failed"
            return (.unavailable(message), healthResourceID)
        }
        guard let session else {
            return (.ok, healthResourceID)
        }
        if let sessionProvider = session.provider,
           sessionProvider.id != selection.instanceId {
            return (.unavailable("Session mismatch"), healthResourceID)
        }
        guard session.phase == .connected else {
            return (.ok, healthResourceID)
        }
        guard session.provider?.id == selection.instanceId else {
            return (.unavailable("Session mismatch"), healthResourceID)
        }
        guard let voice = voice(withID: resolvedVoiceID, in: session.inventory) else {
            return (.missing("Voice unavailable"), healthResourceID)
        }
        let mismatch: ChannelStatus?
        if provider.kind == .ttsKit {
            mismatch = ttsKitLanguageMismatchStatus(
                languageCode: languageCode,
                supportedLanguages: session.supportedLanguages
            )
        } else {
            mismatch = languageMismatchStatus(
                languageCode: languageCode,
                supportedLanguages: session.supportedLanguages,
                normalizedCode: {
                    AppLanguage.normalizedSettingsLanguageIdentifier($0) ?? $0.lowercased()
                },
                format: { "\($0.uppercased()) is not supported for text-to-speech" }
            )
        }
        if let mismatch {
            return (mismatch, healthResourceID)
        }
        if provider.kind != .ttsKit,
           let languageCode,
           AppLanguage.matchesAppleTTSVoiceLanguage(
               settingsLanguageCode: languageCode,
               voiceLanguage: voice.language
           ) == false {
            let voiceLanguage = AppLanguage.normalizedSettingsLanguageIdentifier(voice.language)
                .map { AppLanguage.displayName(for: $0) }
                ?? AppLanguage.appleTTSDisambiguationLabel(for: voice.language)
            return (
                .languageMismatch(
                    """
                    Voice language \(voiceLanguage) does not match \(AppLanguage.displayName(for: languageCode))
                    """
                ),
                healthResourceID
            )
        }
        if provider.kind == .ttsKit {
            let modelID = selectedResourceID ?? TTSModelVariant.defaultForCurrentPlatform.rawValue
            let installed = await hasInstalledTTSModel(
                installables: installables,
                modelID: modelID
            )
            if installed == false {
                return (.missing("TTS model not installed."), healthResourceID)
            }
        }
        return (.ok, healthResourceID)
    }

    private static func languageMismatchStatus(
        languageCode: String?,
        supportedLanguages: [String]?,
        normalizedCode: (String) -> String,
        format: (String) -> String
    ) -> ChannelStatus? {
        guard let languageCode, languageCode.isEmpty == false else { return nil }
        guard let supportedLanguages else { return nil }
        let normalized = normalizedCode(languageCode)
        let isSupported = supportedLanguages.contains { supportedLanguage in
            AppLanguage.matchesNormalizedLanguageIdentifier(
                normalized,
                supportedLanguageCode: supportedLanguage
            )
        }
        guard isSupported == false else { return nil }
        return .languageMismatch(format(languageCode))
    }

    private static func hasInstalledTTSModel(
        installables: StorageInstallablesClient,
        modelID: String
    ) async -> Bool {
        let snapshot = await installables.snapshot(.tts, .ttsKit, modelID)
        guard snapshot?.isComplete == true else {
            return false
        }
        let url = await installables.localURL(.tts, .ttsKit, modelID)
        guard
            let url,
            url.size() > 0
        else {
            return false
        }
        return true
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

    private static func ttsKitLanguageMismatchStatus(
        languageCode: String?,
        supportedLanguages: [String]?
    ) -> ChannelStatus? {
        guard let languageCode, languageCode.isEmpty == false else { return nil }
        guard let supportedLanguages, supportedLanguages.isEmpty == false else { return nil }
        let normalized = AppLanguage.normalizedSettingsLanguageIdentifier(languageCode) ?? languageCode.lowercased()
        let isSupported = supportedLanguages.contains { supportedLanguage in
            AppLanguage.matchesNormalizedLanguageIdentifier(
                normalized,
                supportedLanguageCode: supportedLanguage
            )
        }
        guard isSupported == false else { return nil }

        let supportedList = supportedLanguages
            .map { AppLanguage.displayName(for: $0) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .joined(separator: ", ")
        let selectedLanguage = AppLanguage.displayName(for: normalized)
        return .languageMismatch(
            "TTSKit does not support \(selectedLanguage) 😔. Supported languages: \(supportedList)"
        )
    }
}

extension SetupAggregator {
    struct ServerInferenceSettingsSource: Sendable {
        var current: @Sendable () async -> Bool
        var updates: @Sendable () -> AsyncStream<Bool>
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
