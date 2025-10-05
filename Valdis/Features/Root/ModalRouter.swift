//
//  ModalRouter.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import SwiftUI

// MARK: - Modal Router
enum ModalRoute: Equatable {
    case healthCheck
    // add more: case settings, case ttsPreview, ...
}

@MainActor
final class ModalRouter: ObservableObject {
    @Published var route: ModalRoute? = nil

    func present(_ route: ModalRoute) {
        withAnimation(.easeIn(duration: 0.15)) { self.route = route }
    }

    func dismiss() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.route = nil }
    }
}
