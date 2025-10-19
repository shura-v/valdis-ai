//
//  SetupHealthWorkflow.swift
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

enum SetupHealthCheckKind: Equatable, Sendable {
    case server
    case provider
    case model
    case stt
    case tts
}

struct SetupHealthItemDescriptor: Equatable, Sendable {
    var id: UUID
    var kind: SetupHealthCheckKind
    var title: String
    var symbolSystemName: String?

    init(
        id: UUID = UUID(),
        kind: SetupHealthCheckKind,
        title: String,
        symbolSystemName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.symbolSystemName = symbolSystemName
    }
}

struct SetupHealthWorkflowRequest: Equatable, Sendable {
    var minStepDuration: Duration
}

enum SetupHealthWorkflowEvent: Equatable, Sendable {
    case bootstrap([SetupHealthItemDescriptor])
    case statusChanged(id: UUID, status: SetupHealthStatus)
    case revealNext(id: UUID)
    case finished(allPassed: Bool)
}
