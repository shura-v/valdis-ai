//
//  SetupHealthWorkflowRunner.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import Foundation
import Logging

@MainActor
final class SetupHealthWorkflowRunner {
    private struct RunnerError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let storage: Storage
    private let selection: SelectionContext
    private let sessionFactory: SessionFactory
    private let settings: AppSettings
    private let logger = Logger(label: "SetupHealthWorkflowRunner")

    init(
        storage: Storage,
        settings: AppSettings,
        selection: SelectionContext,
        sessionFactory: SessionFactory
    ) {
        self.storage = storage
        self.settings = settings
        self.selection = selection
        self.sessionFactory = sessionFactory
    }

    func run(request: SetupHealthWorkflowRequest) -> AsyncStream<SetupHealthWorkflowEvent> {
        AsyncStream { continuation in
            let task = Task { [weak self] in
                guard let self else { return }
                await self.execute(request: request, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func execute(
        request: SetupHealthWorkflowRequest,
        continuation: AsyncStream<SetupHealthWorkflowEvent>.Continuation
    ) async {
        let items = makeItems()
        continuation.yield(.bootstrap(items))

        guard items.isEmpty == false else {
            continuation.yield(.finished(allPassed: true))
            continuation.finish()
            return
        }

        let clock = ContinuousClock()
        var allPassed = true

        for item in items {
            if Task.isCancelled {
                continuation.finish()
                return
            }

            continuation.yield(.statusChanged(id: item.id, status: .checking))

            let startedAt = clock.now
            let result = await runCheck(for: item.kind)

            if Task.isCancelled {
                continuation.finish()
                return
            }

            switch result {
            case .success:
                break
            case .failure(let error):
                allPassed = false
                logger.error("\(error.localizedDescription)")
            }

            let elapsed = startedAt.duration(to: clock.now)
            if elapsed < request.minStepDuration {
                do {
                    try await Task.sleep(for: request.minStepDuration - elapsed)
                } catch {
                    continuation.finish()
                    return
                }
            }

            if Task.isCancelled {
                continuation.finish()
                return
            }

            let status: SetupHealthStatus
            switch result {
            case .success:
                status = .ok
            case .failure(let error):
                status = .error(error.localizedDescription)
            }

            continuation.yield(.statusChanged(id: item.id, status: status))
            continuation.yield(.revealNext(id: item.id))
        }

        continuation.yield(.finished(allPassed: allPassed))
        continuation.finish()
    }

    private func makeItems() -> [SetupHealthItemDescriptor] {
        var items: [SetupHealthItemDescriptor] = []

        if settings.isUsingLocalRealtimeServer {
            items.append(
                SetupHealthItemDescriptor(
                    kind: .server,
                    title: "Server",
                    symbolSystemName: "macmini.fill"
                )
            )
        }

        items.append(contentsOf: [
            SetupHealthItemDescriptor(
                kind: .provider,
                title: "Provider",
                symbolSystemName: "compass.drawing"
            ),
            SetupHealthItemDescriptor(
                kind: .model,
                title: "Model",
                symbolSystemName: "brain.fill"
            ),
            SetupHealthItemDescriptor(
                kind: .stt,
                title: "Speech recognition",
                symbolSystemName: "mic.fill"
            ),
            SetupHealthItemDescriptor(
                kind: .tts,
                title: "Text to speech",
                symbolSystemName: "mouth.fill"
            ),
        ])

        return items
    }

    private func runCheck(for kind: SetupHealthCheckKind) async -> Result<Void, Error> {
        switch kind {
        case .server:
            return await checkServer()
        case .provider:
            return await checkProvider()
        case .model:
            return await checkModel()
        case .stt:
            return await checkSTT()
        case .tts:
            return await checkTTS()
        }
    }

    private func checkProvider() async -> Result<Void, Error> {
        guard selection.llmProvider != nil else {
            return .failure(RunnerError(message: "No LLM provider selected"))
        }
        do {
            _ = try await fetchCurrentModels()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func checkServer() async -> Result<Void, Error> {
        if settings.isUsingLocalRealtimeServer {
            let port = settings.realtimeLocalServerPort
            guard (1...65535).contains(port) else {
                return .failure(RunnerError(message: "Invalid local port"))
            }
            return .success(())
        }

        guard settings.realtimeRemoteServerHost.isEmpty == false else {
            return .failure(RunnerError(message: "Remote host is empty"))
        }

        guard let url = settings.realtimeWebSocketURL else {
            return .failure(RunnerError(message: "Remote endpoint is invalid"))
        }

        do {
            try await ping(url: url)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func checkModel() async -> Result<Void, Error> {
        guard let llm = selection.llm, selection.llmProvider != nil else {
            return .failure(RunnerError(message: "No LLM model/provider selected"))
        }
        do {
            let models = try await fetchCurrentModels()
            guard llm.resourceID.isEmpty == false, models.contains(llm.resourceID) else {
                return .failure(RunnerError(message: "Selected LLM model is not available"))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func fetchCurrentModels() async throws -> [String] {
        guard let provider = selection.llmProvider else {
            throw RunnerError(message: "No LLM provider selected")
        }
        let descriptor = ProviderDescriptor(
            kind: provider.providerKind,
            baseURL: provider.baseURL,
            keychainRef: provider.keychainRef
        )
        let session = try await resolveLLMSession(descriptor: descriptor)
        return try await session.listModels()
    }

    private func resolveLLMSession(
        descriptor: ProviderDescriptor
    ) async throws -> ProviderSession<any LLMProvider> {
        if descriptor.keychainRef.isEmpty == false {
            var keychainDescriptor = descriptor
            keychainDescriptor.credentials = nil
            guard let session = await sessionFactory.get(
                LLMProvider.self,
                descriptor: keychainDescriptor
            ) else {
                throw SessionFactoryError.providerUnavailable(
                    "Unable to resolve provider for keychain reference \(descriptor.keychainRef)"
                )
            }
            return session
        }

        var fallbackDescriptor = descriptor
        fallbackDescriptor.keychainRef = ""
        fallbackDescriptor.credentials = descriptor.credentials ?? ""
        guard let session = await sessionFactory.get(
            LLMProvider.self,
            descriptor: fallbackDescriptor
        ) else {
            throw SessionFactoryError.providerUnavailable(
                "Unable to resolve provider without credentials"
            )
        }
        return session
    }

    private func checkSTT() async -> Result<Void, Error> {
        guard let sttSelection = selection.stt, let sttProvider = selection.sttProvider else {
            return .failure(RunnerError(message: "No STT configuration selected"))
        }

        let sttModel = sttSelection.resourceID
        guard sttModel.isEmpty == false else {
            return .failure(RunnerError(message: "No STT model selected"))
        }

        do {
            let session = try await resolveSTTSession(descriptor: ProviderDescriptor(provider: sttProvider))
            let support = await session.loadModelSupport()
            if support.supportedModels.isEmpty == false,
               support.supportedModels.contains(sttModel) == false {
                return .failure(RunnerError(message: "Selected STT model is not supported"))
            }

            if sttProvider.storageKind.requiresDownload {
                let url = await storage.installables.getLocalUrl(cap: .stt, kind: .whisper, resourceID: sttModel)
                let size: Int64 = url?.size() ?? 0
                guard size > 0 else {
                    return .failure(RunnerError(message: "STT model is missing or empty"))
                }
            }

            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func checkTTS() async -> Result<Void, Error> {
        guard let ttsSelection = selection.tts, let ttsProvider = selection.ttsProvider else {
            return .failure(RunnerError(message: "No TTS configured"))
        }

        let voice = ttsSelection.params?.voiceId ?? ""
        do {
            let session = try await resolveTTSSession(descriptor: ProviderDescriptor(provider: ttsProvider))
            let voices = try await session.listVoices()
            let base = baseLang(ttsSelection.resourceID)
            let matching = voices.filter { baseLang($0.language) == base }
            guard matching.isEmpty == false else {
                return .failure(RunnerError(message: "No TTS voices for language \(base)"))
            }
            if voice.isEmpty == false, matching.contains(where: { $0.id == voice }) == false {
                return .failure(RunnerError(message: "Selected TTS voice is not installed"))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func resolveSTTSession(
        descriptor: ProviderDescriptor
    ) async throws -> ProviderSession<any STTProvider> {
        guard let session = await sessionFactory.get(STTProvider.self, descriptor: descriptor) else {
            throw RunnerError(message: "STT provider session is unavailable")
        }
        return session
    }

    private func resolveTTSSession(
        descriptor: ProviderDescriptor
    ) async throws -> ProviderSession<any TTSProvider> {
        guard let session = await sessionFactory.get(TTSProvider.self, descriptor: descriptor) else {
            throw RunnerError(message: "TTS provider session is unavailable")
        }
        return session
    }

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

        try await sendPingAsync(task: task)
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
}
