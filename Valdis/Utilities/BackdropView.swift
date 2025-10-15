//
//  BackdropView.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//

import SwiftUI

// MARK: - macOS реализация (бленд с тем, что под окном)
#if os(macOS)
    public struct Backdrop<Content: View>: View {
        private let material: NSVisualEffectView.Material
        private let state: NSVisualEffectView.State
        private let blending: NSVisualEffectView.BlendingMode
        private let emphasized: Bool
        private let content: Content

        public init(
            material: NSVisualEffectView.Material = .underWindowBackground,
            state: NSVisualEffectView.State = .active,
            blending: NSVisualEffectView.BlendingMode = .behindWindow,
            emphasized: Bool = false,
            @ViewBuilder content: () -> Content
        ) {
            self.material = material
            self.state = state
            self.blending = blending
            self.emphasized = emphasized
            self.content = content()
        }

        public var body: some View {
            ZStack {
                BackdropNSView(
                    material: material,
                    state: state,
                    blending: blending,
                    emphasized: emphasized
                )
                .ignoresSafeArea()

                content
            }
        }
    }

    private struct BackdropNSView: NSViewRepresentable {
        var material: NSVisualEffectView.Material
        var state: NSVisualEffectView.State
        var blending: NSVisualEffectView.BlendingMode
        var emphasized: Bool

        func makeNSView(context: Context) -> NSVisualEffectView {
            let v = NSVisualEffectView()
            v.material = material
            v.alphaValue = 0.5
            v.state = state
            v.blendingMode = blending  // <- ключ: .behindWindow для бленда с подложкой
            v.isEmphasized = emphasized
            v.translatesAutoresizingMaskIntoConstraints = false
            return v
        }

        func updateNSView(_ v: NSVisualEffectView, context: Context) {
            v.material = material
            v.state = state
            v.blendingMode = blending
            v.isEmphasized = emphasized
        }
    }

#else

    // MARK: - Fallback для не-macOS (чтобы проект компилился мультиплатформенно)
    public struct Backdrop<Content: View>: View {
        private let material: Material
        private let content: Content

        public init(
            material: Material = .ultraThin,
            @ViewBuilder content: () -> Content
        ) {
            self.material = material
            self.content = content()
        }

        public var body: some View {
            ZStack {
                Rectangle()
                    .fill(material)
                    .ignoresSafeArea()
                content
            }
        }
    }
#endif
