//
//  LLMProviderSetupViewModel.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation
import SwiftData

@Observable
final class OllamaSetupViewModel {
    enum Status { case none, ok, fail }

    var baseURL: String = "http://127.0.0.1:11343"
    var bearer: String = ""
    
    var isChecking: Bool = false
    var status: Status = .none
   
    private let debouncer = Debouncer()

    @MainActor var canProceed: Bool { status == .ok }
    
    init() {}

    @MainActor
    func checkConnection(deps: AppDependencies) async {
        if isChecking { return }

        let llm = deps.makeLLMFacade(kind: .ollama, baseURL: baseURL, credentials: bearer)
        
        isChecking = true
        status = .none

        // Build engine using factory if provided; otherwise fallback by kind
        let ok = await llm.canConnect()
        status = ok ? .ok : .fail


        isChecking = false
    }

    func scheduleCheck(deps: AppDependencies, after seconds: Double) {
        Task { [weak self] in
            guard let self else { return }
            await self.debouncer.schedule(after: seconds) { [weak self] in
                guard let self else { return }
                await self.checkConnection(deps: deps)
            }
        }
    }

    func cancelPendingChecks() {
        Task { await debouncer.cancel() }
    }
}
