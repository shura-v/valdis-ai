//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//


import Foundation

enum SetupStep: Hashable {
    case providerSetup
    case llmSetup
    case audioSetup

    var title: String {
        switch self {
        case .providerSetup: return "Provider Setup (Call your LLaMA)"
        case .llmSetup:      return "LLM Setup"
        case .audioSetup:    return "Audio Setup"
        }
    }
}
