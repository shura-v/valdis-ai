import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct TranslucentSidebarBackground: View {
    var body: some View {
        VisualEffectContainer()
            .overlay(tintOverlay)
            .ignoresSafeArea()
    }

    private var tintOverlay: some View {
        Color.black.opacity(0.08)
    }
}

private struct VisualEffectContainer: View {
    var body: some View {
        #if os(macOS)
        VisualEffectContainerRepresentable()
        #else
        VisualEffectContainerRepresentable()
        #endif
    }
}

#if os(macOS)
private struct VisualEffectContainerRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.material = .sidebar
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.state = .followsWindowActiveState
        nsView.material = .sidebar
    }
}
#else
private struct VisualEffectContainerRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> UIVisualEffectView {
        let blurEffect = UIBlurEffect(style: .systemMaterial)
        let view = UIVisualEffectView(effect: blurEffect)
        view.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.2)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = UIBlurEffect(style: .systemMaterial)
        uiView.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.2)
    }
}
#endif
