//
//  WorkflowRuntime.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-09.
//

import Foundation
import Logging

actor WorkflowRuntime {
    private let deps: AppDependencies
    private let logger = Logger(label: "WorkflowRuntime")

    init(deps: AppDependencies) {
        self.deps = deps
    }

    func run(_ intent: AppIntent) -> AsyncStream<RuntimeEvent> {
        let graphIntent = GraphIntent(from: intent)
        return AsyncStream { continuation in
            Task {
                do {
                    switch graphIntent {
                    case let .ttsListVoices(providerId, forceRefresh):
                        try await handleListVoices(
                            providerId: providerId,
                            forceRefresh: forceRefresh,
                            continuation: continuation
                        )
                    case let .ttsSelectLanguage(providerId, language):
                        try await handleSelectLanguage(
                            providerId: providerId,
                            language: language,
                            continuation: continuation
                        )
                    case let .ttsSelectVoice(providerId, voiceId):
                        try await handleSelectVoice(
                            providerId: providerId,
                            voiceId: voiceId,
                            continuation: continuation
                        )
                    case let .ttsValidateSelection(providerId):
                        try await handleValidateSelection(
                            providerId: providerId,
                            continuation: continuation
                        )
                    }
                } catch {
                    logger.error("WorkflowRuntime error: \(error.localizedDescription)")
                    continuation.yield(.error(RuntimeError(message: error.localizedDescription)))
                }
                continuation.yield(.completed)
                continuation.finish()
            }
        }
    }

    private func handleListVoices(
        providerId: UUID,
        forceRefresh: Bool,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async throws {
        guard let providerSnapshot = await deps.providerInstances.snapshot(id: providerId),
              providerSnapshot.capability == .tts else {
            throw WorkflowRuntimeError.providerNotFound
        }

        if forceRefresh, providerSnapshot.providerKind == .apple {
            await AppleTTSProvider.invalidateVoiceCache()
        }

        let provider = deps.makeTTSProvider(
            kind: providerSnapshot.providerKind,
            baseURL: providerSnapshot.baseURL,
            keychainRef: providerSnapshot.keychainRef
        )

        let voices = try await MainActor.run {
            try await provider.listVoices()
        }

        let sortedVoices = voices.sorted { $0.name < $1.name }
        let languages = Self.languages(from: sortedVoices)
        let selection = await deps.roleSelection.snapshotTTS()

        var selectedLanguage = selection?.resourceID.nonEmpty
        let previousLanguage = selectedLanguage
        if let lang = selectedLanguage, !languages.contains(lang) {
            selectedLanguage = nil
        }

        if selectedLanguage == nil {
            selectedLanguage = Self.preferredLanguage(from: languages)
        }

        var selectedVoice = selection?.voiceId?.nonEmpty
        let previousVoice = selectedVoice
        if let voice = selectedVoice,
           !Self.voices(sortedVoices, for: selectedLanguage).contains(where: { $0.id == voice }) {
            selectedVoice = nil
        }

        if selectedVoice == nil {
            selectedVoice = Self.voices(sortedVoices, for: selectedLanguage).first?.id
        }

        let instanceId = selection?.instanceId ?? providerSnapshot.id
        let languageChanged = selectedLanguage != previousLanguage
        let voiceChanged = selectedVoice != previousVoice

        if languageChanged || voiceChanged {
            await deps.applySelection(
                capability: .tts,
                providerKind: providerSnapshot.providerKind,
                instanceId: instanceId,
                resourceID: selectedLanguage,
                params: TTSParams(voiceId: selectedVoice),
                clearParams: false
            )
        }

        continuation.yield(.ttsLanguagesListed(languages))
        continuation.yield(.ttsVoicesListed(selectedLanguage: selectedLanguage, voices: sortedVoices))

        if languageChanged {
            continuation.yield(.ttsLanguageSelected(selectedLanguage))
        }
        if voiceChanged {
            continuation.yield(.ttsVoiceSelected(selectedVoice))
        }

        await yieldSelectionValidity(
            expectedProviderId: providerSnapshot.id,
            continuation: continuation
        )
    }

    private func handleSelectLanguage(
        providerId: UUID,
        language: String?,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async throws {
        guard let providerSnapshot = await deps.providerInstances.snapshot(id: providerId),
              providerSnapshot.capability == .tts else {
            throw WorkflowRuntimeError.providerNotFound
        }

        let normalized = language?.nonEmpty
        let selection = await deps.roleSelection.snapshotTTS()
        let instanceId = selection?.instanceId ?? providerSnapshot.id

        await deps.applySelection(
            capability: .tts,
            providerKind: providerSnapshot.providerKind,
            instanceId: instanceId,
            resourceID: normalized,
            params: Optional<TTSParams>.none,
            clearParams: true
        )

        continuation.yield(.ttsLanguageSelected(normalized))
        continuation.yield(.ttsVoiceSelected(nil))

        await yieldSelectionValidity(
            expectedProviderId: providerSnapshot.id,
            continuation: continuation
        )
    }

    private func handleSelectVoice(
        providerId: UUID,
        voiceId: String?,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async throws {
        guard let providerSnapshot = await deps.providerInstances.snapshot(id: providerId),
              providerSnapshot.capability == .tts else {
            throw WorkflowRuntimeError.providerNotFound
        }

        let normalized = voiceId?.nonEmpty
        let selection = await deps.roleSelection.snapshotTTS()
        let instanceId = selection?.instanceId ?? providerSnapshot.id

        if let normalized {
            await deps.applySelection(
                capability: .tts,
                providerKind: providerSnapshot.providerKind,
                instanceId: instanceId,
                resourceID: nil,
                params: TTSParams(voiceId: normalized),
                clearParams: false
            )
        } else {
            await deps.applySelection(
                capability: .tts,
                providerKind: providerSnapshot.providerKind,
                instanceId: instanceId,
                resourceID: nil,
                params: Optional<TTSParams>.none,
                clearParams: true
            )
        }

        continuation.yield(.ttsVoiceSelected(normalized))

        await yieldSelectionValidity(
            expectedProviderId: providerSnapshot.id,
            continuation: continuation
        )
    }

    private func handleValidateSelection(
        providerId: UUID?,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async throws {
        _ = try await validateSelection(
            expectedProviderId: providerId,
            continuation: continuation
        )
    }
}

private enum WorkflowRuntimeError: LocalizedError {
    case providerNotFound

    var errorDescription: String? {
        switch self {
        case .providerNotFound:
            return "The current TTS provider could not be resolved."
        }
    }
}

private extension WorkflowRuntime {
    @discardableResult
    func validateSelection(
        expectedProviderId: UUID?,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async throws -> Bool {
        guard let selection = await deps.roleSelection.snapshotTTS() else {
            continuation.yield(.ttsSelectionValidated(false))
            return false
        }

        guard let providerSnapshot = await deps.providerInstances.snapshot(id: selection.instanceId),
              providerSnapshot.capability == .tts else {
            continuation.yield(.ttsSelectionValidated(false))
            return false
        }

        if let expectedProviderId, expectedProviderId != providerSnapshot.id {
            continuation.yield(.ttsSelectionValidated(false))
            return false
        }

        guard providerSnapshot.providerKind == .apple else {
            continuation.yield(.ttsSelectionValidated(false))
            return false
        }

        let hasLanguage = !selection.resourceID.isEmpty
        let hasVoice = selection.voiceId?.isEmpty == false
        let isValid = hasLanguage && hasVoice
        continuation.yield(.ttsSelectionValidated(isValid))
        return isValid
    }

    func yieldSelectionValidity(
        expectedProviderId: UUID?,
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) async {
        _ = try? await validateSelection(
            expectedProviderId: expectedProviderId,
            continuation: continuation
        )
    }

    static func languages(from voices: [TTSVoice]) -> [String] {
        let bases = Set(voices.map { baseLanguageCode($0.language) })
        return Array(bases).sorted { localizedName(for: $0) < localizedName(for: $1) }
    }

    static func voices(_ voices: [TTSVoice], for language: String?) -> [TTSVoice] {
        guard let language, !language.isEmpty else { return voices }
        return voices.filter { baseLanguageCode($0.language) == language }.sorted { $0.name < $1.name }
    }

    static func baseLanguageCode(_ code: String) -> String {
        let lower = code.lowercased()
        if let dash = lower.firstIndex(of: "-") {
            return String(lower[..<dash])
        }
        return lower
    }

    static func localizedName(for languageCode: String) -> String {
        Locale.current.localizedString(forLanguageCode: languageCode) ?? languageCode
    }

    static func preferredLanguage(from available: [String]) -> String? {
        for preferred in Locale.preferredLanguages {
            let base = baseLanguageCode(preferred)
            if available.contains(base) {
                return base
            }
        }
        return available.first
    }
}

private extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}
