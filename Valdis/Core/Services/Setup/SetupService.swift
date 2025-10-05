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

    init(deps: AppDependencies, selection: SelectionContext, agent: RealtimeAgent) {
        self.transport = TransportSetupService()
        self.llm = LLMSetupService(deps: deps, selection: selection, agent: agent)
        self.stt = STTSetupService()
        self.tts = TTSSetupService()
    }
}
