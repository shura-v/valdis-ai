
//
//  FooterText.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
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

struct SetupContainerTitle: View {
    let text: String
    @Environment(\.setupDisplayContext) private var displayContext

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Group {
            if displayContext == .onboarding {
                Text(.init(self.text))
                    .font(.title)
                    .bold()
                    .padding(.top, 24)
            }
        }
    }
}
