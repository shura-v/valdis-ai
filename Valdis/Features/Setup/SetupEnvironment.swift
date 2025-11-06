//
//  SetupEnvironment.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-06.
//

import SwiftUI

private struct SetupSessionsClientKey: EnvironmentKey {
    static let defaultValue: SetupSessionsClient = .unimplemented
}

private struct SetupSelectionClientKey: EnvironmentKey {
    static let defaultValue: SetupSelectionClient = .unimplemented
}

private struct CapabilitySessionsClientKey: EnvironmentKey {
    static let defaultValue: CapabilitySessionsClient = .unimplemented
}

extension EnvironmentValues {
    var setupSessionsClient: SetupSessionsClient {
        get { self[SetupSessionsClientKey.self] }
        set { self[SetupSessionsClientKey.self] = newValue }
    }

    var setupSelectionClient: SetupSelectionClient {
        get { self[SetupSelectionClientKey.self] }
        set { self[SetupSelectionClientKey.self] = newValue }
    }

    var capabilitySessionsClient: CapabilitySessionsClient {
        get { self[CapabilitySessionsClientKey.self] }
        set { self[CapabilitySessionsClientKey.self] = newValue }
    }
}
