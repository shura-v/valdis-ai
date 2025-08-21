#if os(macOS)
//
//  ContentPresenterBinder.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//

import SwiftUI

struct ContentPresenterBinder: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @EnvironmentObject private var presenter: ContentPresenter
    let windowId: String

    var body: some View {
        Color.clear
            .task { @MainActor in
                presenter.attach(open: { id in openWindow(id: id) },
                                 dismiss: { id in dismissWindow(id: id) })
            }
            .onDisappear { presenter.onWindowDismissed(windowId) }
    }
}
#endif
