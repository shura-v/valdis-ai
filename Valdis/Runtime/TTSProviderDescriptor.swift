//
//  TTSProviderDescriptor.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-13.
//

import Foundation

struct TTSProviderDescriptor: Equatable, Sendable {
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
}
