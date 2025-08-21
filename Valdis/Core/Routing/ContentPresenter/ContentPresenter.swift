//
//  ContentPresenter.swift
//  Valdis
//
//  Cross‑platform single‑instance presenter:
//  • macOS  → opens an auxiliary window (WindowGroup id: "aux")
//  • iOS/iPadOS → shows a sheet
//  Consumers call presenter.present { AnyView } with optional onDismiss.
//

import SwiftUI

// MARK: - Content Presenter
@MainActor
final class ContentPresenter: ObservableObject {
    struct Item {
        let id: String  // semantic route id if needed by your app
        let build: () -> AnyView  // type‑erased content builder
    }

    // Currently presented item (rendered by AuxWindowHost / iOS sheet)
    @Published private(set) var item: Item? = nil

    // iOS/iPadOS sheet state
    @Published var sheetPresented: Bool = false

    // Optional completion provided by caller
    private var onDismiss: (() -> Void)? = nil

    // Handlers bound from a window via Binder (macOS/iOS only)
    private var openHandler: ((String) -> Void)?
    private var dismissHandler: ((String) -> Void)?

    // Decide whether we should open a real window (macOS + iPad) or a sheet (iPhone)
    private var shouldUseWindow: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    // Bind OS window actions to the presenter (wired by Binder inside each WindowGroup)
    func attach(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        self.openHandler = open
        self.dismissHandler = dismiss
    }

    func present(
        onDismiss: (() -> Void)? = nil,
        id: String = "aux",
        @ViewBuilder content: @escaping () -> some View
    ) {
        self.item = Item(id: id, build: { AnyView(content()) })
        self.onDismiss = onDismiss

        if shouldUseWindow {
            openHandler?("aux")
        } else {
            sheetPresented = true
        }
    }

    /// Programmatically dismiss (window/sheet)
    func dismiss() {
        if shouldUseWindow {
            dismissHandler?("aux")
        } else {
            sheetPresented = false
        }
    }

    /// Call when the host actually closed (sheet dismissed / window disappeared)
    func handleDismiss() {
        let cb = onDismiss
        onDismiss = nil
        item = nil
        cb?()
    }

    func onWindowDismissed(_ id: String) {
        if id == "aux" { handleDismiss() }
    }
}
