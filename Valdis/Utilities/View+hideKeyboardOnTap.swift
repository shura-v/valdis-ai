//
//  View+hideKeyboardOnTap.swift
//  Valdis
//
//  Ultra‑minimal helper to dismiss keyboard on outside tap (iOS 17+)
//
#if os(iOS)
import SwiftUI
import UIKit

private struct HideKeyboardOnTapModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background(KeyboardDismissHostingView())
    }
}

private struct KeyboardDismissHostingView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear

        let tapRecognizer = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tapRecognizer.cancelsTouchesInView = false
        view.addGestureRecognizer(tapRecognizer)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    final class Coordinator: NSObject {
        @objc
        func handleTap(_ sender: UITapGestureRecognizer) {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}

public extension View {
    func hideKeyboardOnTap() -> some View {
        modifier(HideKeyboardOnTapModifier())
    }
}
#endif
