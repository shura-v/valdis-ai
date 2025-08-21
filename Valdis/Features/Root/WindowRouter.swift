//
//  WindowRouter.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import Foundation
import SwiftUI

// MARK: - Window Router (macOS)
@MainActor
final class WindowRouter: ObservableObject {
    @Published private(set) var presented: Set<String> = []
    @Published private(set) var lastOpened: String? = nil

    private var openHandler: ((String) -> Void)?
    private var dismissHandler: ((String) -> Void)?

    func attach(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        self.openHandler = open
        self.dismissHandler = dismiss
    }

    func markPresented(_ id: String) { presented.insert(id) }
    func markDismissed(_ id: String) { presented.remove(id) }

    func open(_ id: String) {
        openHandler?(id)
        lastOpened = id
    }

    func close(_ id: String) { dismissHandler?(id) }

    func presentOnce(_ id: String) {
        if presented.contains(id) {
            // Re-open usually brings the window to front on macOS
            open(id)
        } else {
            open(id)
        }
    }

    func toggle(_ id: String) {
        if presented.contains(id) { close(id) } else { open(id) }
    }

    // Convenience
    func openRoot() { open("root") }
    func openSettings() { open("settings") }
    func closeSettings() { close("settings") }
}

/// Binds SwiftUI window environment actions into the router and tracks a specific window's lifecycle.
private struct WindowRouterBinder: View {
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    #endif
    @EnvironmentObject private var windowRouter: WindowRouter
    let windowId: String

    var body: some View {
        Color.clear
            .task { @MainActor in
                #if os(macOS)
                windowRouter.attach(
                    open: { id in openWindow(id: id) },
                    dismiss: { id in dismissWindow(id: id) }
                )
                #endif
            }
            .onAppear { windowRouter.markPresented(windowId) }
            .onDisappear { windowRouter.markDismissed(windowId) }
    }
}
