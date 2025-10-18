//
//  STTProviderDescriptor.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-14.
//

import Foundation

struct STTProviderDescriptor: Equatable, Sendable {
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
}
