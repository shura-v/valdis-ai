//
//  SetupHealthCheck.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import Foundation
import Logging
import SwiftUI

private struct HCError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

public enum SetupHealthStatus: Equatable, Sendable {
    case pending
    case checking
    case ok
    case error(String)
}

public struct SetupHealthItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public var status: SetupHealthStatus
    public let symbolSystemName: String?
    public let run: @Sendable () async -> Result<Void, Error>

    public init(
        id: UUID = UUID(),
        title: String,
        status: SetupHealthStatus = .pending,
        symbolSystemName: String? = nil,
        run: @escaping @Sendable () async -> Result<Void, Error>
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.symbolSystemName = symbolSystemName
        self.run = run
    }

    public static func == (lhs: SetupHealthItem, rhs: SetupHealthItem) -> Bool {
        return lhs.id == rhs.id
            && lhs.status == rhs.status
            && lhs.title == rhs.title
            && lhs.symbolSystemName == rhs.symbolSystemName
    }
}

/// Sequentially runs health checks and reveals rows one-by-one,
/// enforcing a minimum visible "checking" time per step.
@MainActor
public final class SetupHealthCheck: ObservableObject {

    @Published public private(set) var items: [SetupHealthItem]
    @Published public private(set) var visibleCount: Int = 1

    private let deps: AppDependencies
    private let setupService: SetupService
    private let selection: SelectionContext

    private let logger = Logger(label: "SetupHealthCheck")

    public let minStepDuration: Duration

    private var task: Task<Void, Never>?

    /// Designated initializer with custom items.
    init(
        deps: AppDependencies,
        selection: SelectionContext,
        setupService: SetupService,
        minStepDuration: Duration = .milliseconds(404)
    ) {
        self.deps = deps
        self.selection = selection
        self.setupService = setupService
        self.items = []
        self.minStepDuration = minStepDuration
        self.items = makeItems()
    }

    deinit { task?.cancel() }

    private func makeItems() -> [SetupHealthItem] {
        var items: [SetupHealthItem] = []

        if deps.settings.isUsingLocalRealtimeServer {
            let serverItem = SetupHealthItem(title: "Realtime server", symbolSystemName: "macmini.fill") {
                [weak self] in
                guard let self else { return .failure(HCError(message: "HealthCheck deallocated")) }
                return await self.checkServer()
            }
            items.append(serverItem)
        }

        let providerItem = SetupHealthItem(title: "Provider", symbolSystemName: "compass.drawing") { [weak self] in
            guard let self else { return .failure(HCError(message: "HealthCheck deallocated")) }
            return await self.checkProvider()
        }

        items.append(contentsOf: [
            providerItem,
            SetupHealthItem(title: "Model", symbolSystemName: "brain.fill") { [weak self] in
                guard let self else { return .failure(HCError(message: "HealthCheck deallocated")) }
                return await self.checkModel()
            },
            SetupHealthItem(title: "Speech recognition", symbolSystemName: "mic.fill") { [weak self] in
                guard let self else { return .failure(HCError(message: "HealthCheck deallocated")) }
                return await self.checkSTT()
            },
            SetupHealthItem(title: "Text to speech", symbolSystemName: "mouth.fill") { [weak self] in
                guard let self else { return .failure(HCError(message: "HealthCheck deallocated")) }
                return await self.checkTTS()
            },
        ])

        return items
    }

    func checkProvider() async -> Result<Void, Error> {
        guard selection.llmProvider != nil else {
            return .failure(HCError(message: "No LLM provider selected"))
        }
        let isConnected = await setupService.llm.ensureAgentConnected(timeout: 5)
        guard isConnected else {
            return .failure(HCError(message: "Realtime agent is not connected yet"))
        }
        do {
            _ = try await setupService.llm.getCurrentModels()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func checkServer() async -> Result<Void, Error> {
        if deps.settings.isUsingLocalRealtimeServer {
            let port = deps.settings.realtimeLocalServerPort
            guard (1...65535).contains(port) else {
                return .failure(HCError(message: "Invalid local port"))
            }
            return .success(())
        }

        guard !deps.settings.realtimeRemoteServerHost.isEmpty else {
            return .failure(HCError(message: "Remote host is empty"))
        }

        guard let url = deps.settings.realtimeWebSocketURL else {
            return .failure(HCError(message: "Remote endpoint is invalid"))
        }

        do {
            try await ping(url: url)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func checkModel() async -> Result<Void, Error> {
        guard let llm = selection.llm, selection.llmProvider != nil else {
            return .failure(HCError(message: "No LLM model/provider selected"))
        }
        do {
            let models = try await setupService.llm.getCurrentModels()
            guard !llm.resourceID.isEmpty, models.contains(llm.resourceID) else {
                return .failure(HCError(message: "Selected LLM model is not available"))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func checkSTT() async -> Result<Void, Error> {
        let sttModel = selection.stt?.resourceID ?? ""
        guard !sttModel.isEmpty else {
            return .failure(HCError(message: "No STT model selected"))
        }
        let url = await deps.installables.getLocalUrl(cap: .stt, kind: .whisper, resourceID: sttModel)
        let size: Int64 = url?.size() ?? 0
        guard size > 0 else {
            return .failure(HCError(message: "STT model is missing or empty"))
        }
        return .success(())
    }

    func checkTTS() async -> Result<Void, Error> {
        let ctx = await deps.acquireCurrentTTS(from: selection)
        guard let (tts, roleSelection) = ctx else {
            return .failure(HCError(message: "No TTS configured"))
        }
        let voice = roleSelection.params?.voiceId ?? ""
        do {
            let voices = try await tts.listVoices()
            let base = baseLang(roleSelection.resourceID)
            let matching = voices.filter { baseLang($0.language) == base }
            guard !matching.isEmpty else {
                return .failure(HCError(message: "No TTS voices for language \(base)"))
            }
            if !voice.isEmpty, !matching.contains(where: { $0.id == voice }) {
                return .failure(HCError(message: "Selected TTS voice is not installed"))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Helpers

    private func baseLang(_ code: String) -> String {
        let lower = code.lowercased()
        if let idx = lower.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            return String(lower[..<idx])
        }
        return lower
    }

    private func ping(url: URL) async throws {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        let task = session.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        try await withTimeout(seconds: 4) {
            try await self.sendPingAsync(task: task)
        }
    }

    private func withTimeout<T>(seconds: Double, _ op: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                throw URLError(.timedOut)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func sendPingAsync(task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
    // MARK: - Control

    public func start(restart: Bool = false) {
        if restart { reset() }
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.runAll()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }

    public func reset() {
        cancel()
        for i in items.indices {
            updateItem(i) { $0.status = .pending }
        }
        visibleCount = min(1, items.count)
    }

    // MARK: - Internals
    private func runAll() async {
        for i in items.indices {
            if Task.isCancelled { break }
            await runCheckKeepingMinDelay(index: i)
            revealNext(after: i)
        }
        task = nil
    }

    private func runCheckKeepingMinDelay(index i: Int) async {
        guard items.indices.contains(i) else { return }

        updateItem(i) { $0.status = .checking }

        let clock = ContinuousClock()
        let t0 = clock.now

        let result = await items[i].run()

        // Enforce minimal display time for the spinner
        let elapsed = t0.duration(to: clock.now)
        if elapsed < minStepDuration {
            try? await Task.sleep(for: minStepDuration - elapsed)
        }

        switch result {
        case .success:
            updateItem(i) { $0.status = .ok }
        case .failure(let error):
            logger.error("\(error.localizedDescription)")
            updateItem(i) { $0.status = .error(error.localizedDescription) }
        }
    }

    private func revealNext(after index: Int) {
        withAnimation(.easeInOut) {
            visibleCount = min(items.count, index + 2)
        }
    }

    /// Safely mutate an item within the `@Published` array so SwiftUI observes the change.
    private func updateItem(_ index: Int, mutate: (inout SetupHealthItem) -> Void) {
        guard items.indices.contains(index) else { return }
        var item = items[index]
        mutate(&item)
        items[index] = item  // triggers @Published
    }
}
