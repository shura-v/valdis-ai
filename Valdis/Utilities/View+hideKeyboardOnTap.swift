//
//  View+hideKeyboardOnTap.swift
//  Valdis
//
//  UIKit-backed helper to dismiss the keyboard without interfering with controls.
//
#if os(iOS)
import SwiftUI
import UIKit

public extension View {
    func hideKeyboardOnTap() -> some View {
        background(HideKeyboardInstaller())
    }
}

private struct HideKeyboardInstaller: UIViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            guard let hostView = uiView.superview else { return }
            context.coordinator.installGesture(in: hostView)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var gesture: UITapGestureRecognizer?

        func installGesture(in view: UIView) {
            guard gesture?.view !== view else { return }

            if let gesture, let attachedView = gesture.view {
                attachedView.removeGestureRecognizer(gesture)
            }

            let tapGesture = UITapGestureRecognizer(target: view, action: #selector(UIView.endEditing))
            tapGesture.cancelsTouchesInView = false
            tapGesture.delegate = self
            view.addGestureRecognizer(tapGesture)
            gesture = tapGesture
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let touchedView = touch.view else { return true }

            if touchedView is UIControl { return false }

            var responder: UIResponder? = touchedView
            while let current = responder {
                if current is UITextField || current is UITextView {
                    return false
                }
                responder = current.next
            }

            return true
        }
    }
}
#endif
