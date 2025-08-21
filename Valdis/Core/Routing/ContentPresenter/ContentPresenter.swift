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
        let id: String                      // semantic route id if needed by your app
        let build: () -> AnyView            // type‑erased content builder
    }

    // Currently presented item (rendered by AuxWindowHost / iOS sheet)
    @Published private(set) var item: Item? = nil

    // iOS/iPadOS sheet state
    #if !os(macOS)
    @Published var sheetPresented: Bool = false
    #endif

    // Optional completion provided by caller
    private var onDismiss: (() -> Void)? = nil

    // Handlers bound from a window via Binder (macOS only)
    #if os(macOS)
    private var openHandler: ((String) -> Void)?
    private var dismissHandler: ((String) -> Void)?
    #endif

    // Bind OS window actions to the presenter (wired by Binder inside each WindowGroup)
    #if os(macOS)
    func attach(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        self.openHandler = open
        self.dismissHandler = dismiss
    }
    #endif

    /// Present a single content instance. Replaces existing content if already open.
    func present(onDismiss: (() -> Void)? = nil,
                 id: String = "aux",
                 @ViewBuilder content: @escaping () -> some View) {
        self.item = Item(id: id, build: { AnyView(content()) })
        self.onDismiss = onDismiss
        #if os(macOS)
        openHandler?("aux")
        #else
        sheetPresented = true
        #endif
    }

    /// Programmatically dismiss (window/sheet)
    func dismiss() {
        #if os(macOS)
        dismissHandler?("aux")
        #else
        sheetPresented = false
        #endif
    }

    /// Call when the host actually closed (sheet dismissed / window disappeared)
    func handleDismiss() {
        let cb = onDismiss
        onDismiss = nil
        item = nil
        cb?()
    }

    // macOS: invoked by binder when a specific window goes away
    #if os(macOS)
    func onWindowDismissed(_ id: String) {
        if id == "aux" { handleDismiss() }
    }
    #endif
}
