//
//  SetupDisplayContext.swift
//  Valdis
//
//  Created by super on 15.10.2025.
//
import SwiftUI


enum SetupDisplayContext: Equatable {
    case onboarding
    case settings
}

private struct SetupDisplayContextKey: EnvironmentKey {
    static let defaultValue: SetupDisplayContext = .onboarding
}

extension EnvironmentValues {
    var setupDisplayContext: SetupDisplayContext {
        get { self[SetupDisplayContextKey.self] }
        set { self[SetupDisplayContextKey.self] = newValue }
    }
}

extension View {
    func setupDisplayContext(_ context: SetupDisplayContext) -> some View {
        environment(\.setupDisplayContext, context)
    }
}

