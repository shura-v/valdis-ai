//
//  AppRootContainer.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import SwiftUI

struct AppRootContainer<Content: View>: View {
    @EnvironmentObject private var modalRouter: ModalRouter
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ZStack {
            content()
            overlay
        }
        #if os(iOS)
        .overlay(alignment: .center) {
            KeyboardDismissRecognizer()
        }
        #endif
    }

    @ViewBuilder
    private var overlay: some View {
        if let route = modalRouter.route {
            switch route {
            case .healthCheck:
                ZStack {
                    Rectangle()
                        .fill(.black.opacity(0.6))
                        .ignoresSafeArea()
                        .transition(.opacity)

                    SetupHealthCard(onClose: {
                        modalRouter.dismiss()
                    }) {
                        modalRouter.dismiss()
                    }
                    .transition(.scale.combined(with: .opacity))
                    .shadow(radius: 24)
                }
            }
        }
    }
}
