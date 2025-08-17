//
//  LLMProviderSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation
import SwiftData

@MainActor
@Observable
final class OllamaSetupViewModel {
    enum Status { case none, ok, fail }

    var defaultURL: String = ProviderDefaults.LLM.Ollama.localBaseURL
    var baseURL: String = ""
    var bearer: String = ""
    var keychainRef: String = ""

    var isChecking: Bool = false
    var status: Status = .none
    var errorMessage: String?

    private let debouncer = Debouncer()

    func attachInstance(instance: ProviderInstance) {
        baseURL = instance.baseURL
        keychainRef = instance.keychainRef
    }

    func checkConnection(deps: AppDependencies) async {
        baseURL = baseURL.normalizedURL()
        if isChecking { return }

        isChecking = true
        status = .none

        // Prefer Keychain (keychainRef) unless the user explicitly typed a raw token in this session.
        let trimmedBearer = bearer.trimmingCharacters(in: .whitespacesAndNewlines)
        let llm =
            !trimmedBearer.isEmpty
            ? deps.makeLLMFacade(kind: .ollama, baseURL: baseURL, credentials: trimmedBearer)
            : deps.makeLLMFacade(kind: .ollama, baseURL: baseURL, keychainRef: keychainRef)
      
        do {
            try await llm.probeConnection()
            status = .ok
            errorMessage = nil
        } catch {
            status = .fail
            errorMessage = error.localizedDescription
        }

        isChecking = false
    }

    func scheduleCheck(deps: AppDependencies, after seconds: Double) {
        Task { [weak self] in
            guard let self = self else { return }
            await self.debouncer.schedule(after: seconds) { [weak self] in
                guard let self = self else { return }
                await self.checkConnection(deps: deps)
            }
        }
    }

    func cancelPendingChecks() {
        Task { await debouncer.cancel() }
    }
}
