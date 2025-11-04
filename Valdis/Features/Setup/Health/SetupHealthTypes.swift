//
//  SetupHealth.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import Foundation

public enum SetupHealthStatus: Equatable, Sendable {
    case pending
    case checking
    case ok
    case error(String)
}

enum SetupHealthCheckKind: Hashable, Sendable {
    case llm
    case stt
    case tts
}
