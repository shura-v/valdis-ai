//
//  HealthCheckOverlay.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import ComposableArchitecture
import SwiftUI

private struct SetupHealthOverlay: ViewModifier {
    @Binding var isPresented: Bool
    let store: StoreOf<SetupHealthCheckFeature>

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    ZStack {
                        Rectangle()
                            .fill(.black.opacity(0.6))
                            .ignoresSafeArea()
                            .transition(.opacity)

                        SetupHealthCard(store: store) {
                            withAnimation(.easeInOut) {
                                isPresented = false
                            }
                        }
                        .transition(.scale.combined(with: .opacity))
                        .shadow(radius: 24)
                    }
                }
            }
    }
}

extension View {
    func setupHealthOverlay(
        isPresented: Binding<Bool>,
        store: StoreOf<SetupHealthCheckFeature>
    ) -> some View {
        modifier(SetupHealthOverlay(isPresented: isPresented, store: store))
    }
}
