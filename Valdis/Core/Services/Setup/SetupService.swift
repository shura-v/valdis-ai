//
//  SetupService.swift
//  Valdis
//
//  Centralized onboarding/config services extracted from setup view models.
//  ViewModels will be removed; Views call these services directly.
//

import Foundation
import Observation

// MARK: - Root Setup Service (facade)

@MainActor
@Observable
final class SetupService: ObservableObject {
    let transport: TransportSetupService
    let llm: LLMSetupService
    let stt: STTSetupService
    let tts: TTSSetupService
    let agent: RealtimeAgent

    init(deps: AppDependencies, agent: RealtimeAgent) {
        self.agent = agent
        self.transport = TransportSetupService(settings: deps.settings, agent: agent)
        self.llm = LLMSetupService()
        self.stt = STTSetupService()
        self.tts = TTSSetupService()
    }
}

// MARK: - Transport (Realtime) Setup

@MainActor
@Observable
final class TransportSetupService {
    enum State: Equatable { case idle, poking, ok, error(String) }

    struct Endpoint: Equatable {
        let url: URL           // ws(s)://host:port/<base>/api/v1/realtime
        let storedHost: String // e.g. "wss://ms.tail6f3c91.ts.net/base"
        let port: Int
    }

    private let settings: AppSettingsType
    private let agent: RealtimeAgent

    var state: State = .idle

    init(settings: AppSettingsType, agent: RealtimeAgent) {
        self.settings = settings
        self.agent = agent
    }

    /// Normalize user input (host + port) into a concrete websocket endpoint.
    /// Rules:
    ///  - Accepts host with or without scheme
    ///  - http/https → ws/wss
    ///  - localhost/127.0.0.1 → ws
    ///  - Private nets (10.*, 172.16–31.*, 192.168.*, 100.64–100.127) → ws
    ///  - *.ts.net (MagicDNS/Serve TLS) → wss
    ///  - Honors base path only when scheme is present
    func normalize(host hostInput: String, port portInput: String) -> Endpoint? {
        let trimmed = hostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let compsIn = URLComponents(string: trimmed)
        let hasScheme = (compsIn?.scheme != nil)

        // Extract host (не подставляем path как host, если схемы нет)
        let rawHost: String = {
            if let h = compsIn?.host, !h.isEmpty {
                return h
            } else {
                return trimmed
            }
        }()

        // Base path только если схему явно ввели (wss://host/base)
        let basePath: String = {
            guard hasScheme, let p = compsIn?.path, !p.isEmpty, p != "/" else { return "" }
            return "/" + p.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }()

        // Choose scheme
        let scheme: String = {
            if let s = compsIn?.scheme?.lowercased() {
                switch s {
                case "ws", "wss": return s
                case "http":       return "ws"
                case "https":      return "wss"
                default:            return "ws"
                }
            } else {
                if isLocalHost(rawHost) || isPrivateNetwork(rawHost) { return "ws" }
                if rawHost.hasSuffix(".ts.net") { return "wss" }
                return "wss"
            }
        }()

        guard let port = Int(portInput), (1...65535).contains(port) else { return nil }

        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = rawHost
        comps.port = port
        comps.path = basePath + "/api/v1/realtime"
        comps.query = nil
        comps.fragment = nil

        guard let url = comps.url else { return nil }
        let storedHost = "\(scheme)://\(rawHost)\(basePath)"
        return Endpoint(url: url, storedHost: storedHost, port: port)
    }

    /// Real WebSocket ping to ensure the server is reachable.
    func poke(endpoint: Endpoint) async -> Bool {
        state = .poking
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: endpoint.url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        do {
            try await sendPingAsync(task)
            state = .ok
            return true
        } catch {
            state = .error(error.localizedDescription)
            return false
        }
    }

    /// Persist endpoint and reconnect the Assistant client.
    func saveAndReconnect(_ ep: Endpoint) {
        settings.realtimeRemoteServerHost = ep.storedHost
        settings.realtimeLocalServerPort = ep.port
        
        if let url = settings.realtimeWebSocketURL {
            agent.connect(url: url)
        }
    }

    // MARK: Helpers
    private func sendPingAsync(_ task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (cc: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error = error { cc.resume(throwing: error) } else { cc.resume() }
            }
        }
    }

    private func isLocalHost(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1"
    }
    private func isPrivateNetwork(_ host: String) -> Bool {
        if host.hasPrefix("10.") { return true }
        if host.hasPrefix("192.168.") { return true }
        if host.hasPrefix("172.") { return true } // 172.16–31.* (достаточно для эвристики)
        if host.hasPrefix("100.") { return true } // 100.64–100.127 (Tailscale CGNAT)
        return false
    }
}

// MARK: - LLM Setup

@MainActor
@Observable
final class LLMSetupService {
    enum State: Equatable { case idle, working, ready, error(String) }

    // Data bound to UI
    var state: State = .idle
    var models: [String] = []                  // Available model IDs from provider
    var selectedModelID: String = ""          // Currently chosen model ID
    var missingPreviouslySelectedModel: String? = nil

    // Convenience computed bindings for legacy views
    var isLoading: Bool { if case .working = state { return true } else { return false } }
    var errorMessage: String? { if case .error(let m) = state { return m } else { return nil } }

    init() {}

    /// Fetch available models from the selected provider instance.
    /// Mirrors logic from `LLMSetupViewModel.fetchModels(...)`.
    func fetchModels(
        deps: AppDependencies,
        kind: ProviderKind?,
        baseURL: String,
        keychainRef: String,
        previouslySelected: String? = nil
    ) async {
        if isLoading { return }
        state = .working
        defer { if case .working = state { state = .ready } }

        guard let kind = kind else {
            state = .error("Unknown provider kind")
            return
        }

        do {
            let llm = deps.makeLLMFacade(kind: kind, baseURL: baseURL, keychainRef: keychainRef)
            let newModels = try await llm.listModels()
            self.models = newModels

            // Determine selection
            if let prev = previouslySelected, !prev.isEmpty {
                // keep previous if still available
                if newModels.contains(prev) {
                    selectedModelID = prev
                    missingPreviouslySelectedModel = nil
                } else {
                    // remember it's missing to show warning in UI
                    missingPreviouslySelectedModel = prev
                    selectedModelID = prev
                }
            } else if selectedModelID.isEmpty, let first = newModels.first {
                selectedModelID = first
                missingPreviouslySelectedModel = nil
            } else {
                // keep current selection if present in list, else mark missing
                if newModels.contains(selectedModelID) {
                    missingPreviouslySelectedModel = nil
                } else if !selectedModelID.isEmpty {
                    missingPreviouslySelectedModel = selectedModelID
                }
            }

            // success → state will flip to .ready in defer
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    /// Apply chosen model to selection repository.
    /// This mirrors what the View did via deps.applySelection(...).
    func applySelection(
        deps: AppDependencies,
        providerKind: ProviderKind,
        instanceId: UUID,
        modelID: String
    ) async {
        guard !modelID.isEmpty else { return }
        selectedModelID = modelID
        await deps.applySelection(
            capability: .llm,
            providerKind: providerKind,
            instanceId: instanceId,
            resourceID: modelID
        )
    }
}

// MARK: - STT (Whisper) Setup

@MainActor
@Observable
final class STTSetupService {
    enum State: Equatable { case idle, working, installed, error(String) }
    struct Package: Identifiable, Equatable { let id: String; let displayName: String; let sizeMB: Int }

    var state: State = .idle
    var installedPackages: [Package] = []
    var selectedModelID: String? = nil

    init() {}

    func ensureInstalled(variant modelID: String) async {
        state = .working
        // TODO: download artifacts, register via deps.installables.edit(...)
        // Stub:
        installedPackages.append(Package(id: modelID, displayName: modelID, sizeMB: 500))
        state = .installed
    }

    func uninstall(modelID: String) async {
        // TODO: deps.installables.delete(...)
        installedPackages.removeAll { $0.id == modelID }
        if selectedModelID == modelID { selectedModelID = nil }
    }

    func selectModel(_ modelID: String) {
        selectedModelID = modelID
        // TODO: deps.applySelection(cap: .stt, providerKind: .whisper, instanceId: <id>, resourceID: modelID)
    }
}

// MARK: - TTS (Apple or others) Setup

@MainActor
@Observable
final class TTSSetupService {
    enum State: Equatable { case idle, listing, ready, speaking, error(String) }
    struct Voice: Identifiable, Equatable { let id: String; let language: String; let name: String }

    var state: State = .idle
    var voices: [Voice] = []
    var selectedVoiceID: String? = nil
    var selectedLanguage: String? = nil

    init() {}

    func listVoices() async {
        state = .listing
        // TODO: load via Apple TTS or server capabilities
        // Stub sample list
        voices = [Voice(id: "siri_fiona", language: "en-US", name: "Fiona"),
                  Voice(id: "siri_milena", language: "ru-RU", name: "Milena")]
        state = .ready
    }

    func testVoice(_ text: String) async {
        state = .speaking
        // TODO: call TTS engine to speak preview
        // Stub: delay to imitate speaking
        try? await Task.sleep(nanoseconds: 500_000_000)
        state = .ready
    }

    func selectVoice(language: String, voiceID: String) {
        selectedLanguage = language
        selectedVoiceID = voiceID
        // TODO: deps.applySelection(cap: .tts, providerKind: .apple, instanceId: <id>, resourceID: language, params: TTSParams(voiceId: voiceID))
    }
}
