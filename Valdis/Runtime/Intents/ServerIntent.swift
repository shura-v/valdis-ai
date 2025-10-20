//
//  ServerIntent.swift
//  Valdis
//
//  Created by OpenAI on 2025-10-27.
//

import Foundation

enum ServerAppIntent: Equatable, Sendable {
    case reconfigure(RealtimeServerReconfigureIntent)
    case startLocal(RealtimeServerStartIntent)
    case stopLocal(RealtimeServerStopIntent)
}

enum ServerGraphIntent: Equatable, Sendable {
    case reconfigure(RealtimeServerReconfigureIntent)
    case startLocal(RealtimeServerStartIntent)
    case stopLocal(RealtimeServerStopIntent)
}

struct RealtimeServerStartIntent: Equatable, Sendable {
    var instanceId: UUID
    var port: Int
}

struct RealtimeServerStopIntent: Equatable, Sendable {
    var instanceId: UUID
}

struct RealtimeServerReconfigureIntent: Equatable, Sendable {
    var instanceId: UUID
    var configuration: RealtimeServerConfiguration
}

enum RealtimeServerConfiguration: Equatable, Sendable {
    case local(port: Int)
    case remote(host: String, port: Int)
}

enum RealtimeServerWorkflowStatus: Equatable, Sendable {
    case idle
    case starting(port: Int)
    case running(port: Int)
    case stopping(currentPort: Int?)
    case remote(host: String, port: Int)
    case failed(RealtimeServerWorkflowFailure)
}

struct RealtimeServerWorkflowFailure: Equatable, Sendable {
    var message: String
    var detail: String?
    var attemptedPort: Int?
    var code: Int?
    var domain: String?
}
