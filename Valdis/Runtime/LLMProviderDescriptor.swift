//
//  LLMProviderDescriptor.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-15.
//

import Foundation

struct LLMProviderDescriptor: Equatable, Sendable {
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
}
