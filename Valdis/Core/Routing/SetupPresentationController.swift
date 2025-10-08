//
//  SetupPresentationController.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import SwiftUI

#if os(macOS)
    import AppKit
#endif

@MainActor
final class SetupPresentationController: ObservableObject {
    #if os(iOS)
        @Published var isSheetPresented: Bool = false
    #endif

    private var onDismiss: (() -> Void)?
    var defaultDismissHandler: (() -> Void)?

    func present(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
        #if os(iOS)
            isSheetPresented = true
        #else
            NSApp.activate(ignoringOtherApps: true)
            NSApp.mainMenu?.items.first?.submenu?.performActionForItem(at: 2)
        #endif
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
