//
//  LLMProviderSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation
import SwiftData

@Observable
final class LLMProviderSetupViewModel {
    enum Status { case none, ok, fail }

    let kind: LLMProviderKind
    private weak var deps: AppDependencies?

    init(_ kind: LLMProviderKind) {
        self.kind = kind
    }

    var baseURL: String = ""
    /// Generic secrets bag keyed by SecretKind (e.g., .bearer)
    var secrets: Secrets = Secrets()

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

        // Build engine using factory if provided; otherwise fallback by kind
        let engine = LLMProviderFactory.make(
            kind: kind,
            baseURL: normalized,
            secrets: secrets
        )

        let ok = await engine.ping()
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
            // keep deps for engine factory usage
            self.deps = deps
            self.secrets.clear()

            if let cfg = try deps.llmRepo.current(kind: kind) {
                // baseURL: if empty, use provider default
                self.baseURL =
                    cfg.baseURL.isEmpty ? defaultURL(for: kind) : cfg.baseURL

                // load required secrets for this config into the bag
                let required = cfg.requiredSecretsKinds
                for k in required {
                    let secret = try deps.secretRepo.getSecret(
                        kind: k,
                        for: cfg.id
                    )
                    if let secret {
                        self.secrets.set(secret)
                    }
                }

                // reset UI status
                self.status = .none
            } else {
                self.baseURL = defaultURL(for: kind)
                self.status = .none
            }
        } catch {
            print("Failed to prefill LLM config: \(error)")
        }
    }

    private func defaultURL(for kind: LLMProviderKind) -> String {
        switch kind {
        case .ollama:
            return OllamaProvider.defaultURL
        }
    }
}
