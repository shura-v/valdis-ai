//
//  ProviderDescriptor.swift
//  Valdis
//
//  Created by Codex on 2025-09-26.
//

import Foundation

struct ProviderDescriptor: Equatable, Sendable {
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
    var credentials: String?

    init(
        kind: ProviderKind,
        baseURL: String = "",
        keychainRef: String = "",
        credentials: String? = nil
    ) {
        self.kind = kind
        self.baseURL = baseURL
        self.keychainRef = keychainRef
        self.credentials = credentials
    }
}
