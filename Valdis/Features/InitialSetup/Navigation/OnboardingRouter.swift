//
//  OnboardingRouter.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//


import SwiftUI

enum OnboardingRoute: Equatable { case welcome, setup }

@MainActor
final class OnboardingRouter: ObservableObject {
    @Published var route: OnboardingRoute

    init(isFirstLaunch: Bool) {
        self.route = isFirstLaunch ? .welcome : .setup
    }

    func startSetup() { route = .setup }
    func backToWelcome() { route = .welcome }
}
