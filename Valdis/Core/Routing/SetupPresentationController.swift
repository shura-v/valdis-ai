//
//  SetupPresentationController.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import SwiftUI

@MainActor
final class SetupPresentationController: ObservableObject {
    #if os(iOS)
        @Published var isSheetPresented: Bool = false
    #endif
    @Published var pendingStep: SetupStep?

    private var onDismiss: (() -> Void)?
    var defaultDismissHandler: (() -> Void)?

    #if os(macOS)
        private var openSettingsAction: (@Sendable @MainActor () -> Void)?

        func registerOpenSettings(_ action: @escaping @Sendable @MainActor () -> Void) {
            openSettingsAction = action
        }
    #endif

    func present(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
        #if os(iOS)
            isSheetPresented = true
        #else
            openSettingsAction?()
        #endif
    }

    func present(step: SetupStep, onDismiss: (() -> Void)? = nil) {
        pendingStep = step
        present(onDismiss: onDismiss)
    }

    func consumePendingStep() -> SetupStep? {
        defer { pendingStep = nil }
        return pendingStep
    }

    func handleDismiss() {
        let handler = onDismiss ?? defaultDismissHandler
        onDismiss = nil
        handler?()
        #if os(iOS)
            isSheetPresented = false
        #endif
    }
}
