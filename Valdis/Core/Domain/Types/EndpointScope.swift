//
//  EndpointScope.swift
//  Valdis
//
//  Created by ChatGPT on 2025-12-11.
//

public enum EndpointScope: String, Codable, Hashable, Sendable, CaseIterable {
    /// Endpoint lives entirely within the current application process (e.g. embedded runtimes).
    case inApp
    /// Endpoint executes on the local device but outside the application process.
    case onDevice
    /// Endpoint targets infrastructure outside the current device.
    case remote
}
