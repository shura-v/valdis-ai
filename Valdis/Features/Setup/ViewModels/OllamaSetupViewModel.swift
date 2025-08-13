//
//  OllamaSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation

@Observable
final class ProviderStepViewModel {
    enum Status { case none, ok, fail }
    
    var baseURL: String = ""
    var bearerToken: String = ""
    var isChecking: Bool = false
    var status: Status = .none
    
    private let debouncer = Debouncer()
    
    @MainActor var canProceed: Bool { status == .ok }
    
    @MainActor
    func checkConnection() async {
        if isChecking { return }
        let normalized = baseURL.normalizedURL()
        baseURL = normalized
        if normalized.isEmpty {
            status = .none
            return
        }
        isChecking = true
        status = .none
        let client = DefaultOllamaClient(
            baseURL: normalized,
            bearer: bearerToken.isEmpty ? nil : bearerToken
        )
        let ok = await client.ping()
        isChecking = false
        status = ok ? .ok : .fail
    }
    
    func scheduleCheck(after seconds: Double) {
        Task { [weak self] in
            guard let self else { return }
            await self.debouncer.schedule(after: seconds) { [weak self] in
                guard let self else { return }
                await self.checkConnection()
            }
        }
    }
    
    func cancelPendingChecks() {
        Task { await debouncer.cancel() }
    }
    
    @MainActor
    func prefillFromRepo(_ deps: AppDependencies) async {
        do {
            if let cfg = try deps.llmRepo.current(kind: .ollama) {
                // baseURL: если пустая строка, подставляем дефолт
                self.baseURL = cfg.baseURL.isEmpty
                    ? DefaultOllamaClient.defaultURL
                    : cfg.baseURL

                // bearerToken из Keychain
                let requiredCredentialKinds = cfg.requiredCredentialKinds
                for secretKind in requiredCredentialKinds {
                    if let secret = try deps.llmRepo.getSecret(for: cfg.id, kind: secretKind) {
                        switch secretKind {
                        case .bearer:
                            self.bearerToken = secret
                        }
                    }
                }

                // чтобы UI не показывал старый статус
                self.status = .none
            } else {
                // Если записи нет — дефолтный baseURL
                self.baseURL = DefaultOllamaClient.defaultURL
                self.bearerToken = ""
                self.status = .none
            }
        } catch {
            print("Failed to prefill Ollama config: \(error)")
        }
    }
}
