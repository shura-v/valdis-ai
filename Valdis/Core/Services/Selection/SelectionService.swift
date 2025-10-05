//
//  SelectionService.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-09-25.
//

import Foundation

@MainActor
final class SelectionService {
    private let deps: AppDependencies
    private let selection: SelectionContext

    init(deps: AppDependencies, selection: SelectionContext) {
        self.deps = deps
        self.selection = selection
    }

    func activeLLM() -> (facade: any LLMFacadeType, RoleSelectionSnapshot<LLMParams>)? {
        deps.acquireCurrentLLM(from: selection)
    }
}
