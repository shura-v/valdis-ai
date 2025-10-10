import SwiftUI

#if os(iOS)
import UIKit
struct KeyboardDismissRecognizer: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PassthroughView {
        let view = PassthroughView()
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async {
            context.coordinator.registerIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: PassthroughView, context: Context) {
        DispatchQueue.main.async {
            context.coordinator.registerIfNeeded(from: uiView)
        }
    }

    final class Coordinator: NSObject {
        private weak var gesture: UITapGestureRecognizer?

        func registerIfNeeded(from view: UIView) {
            guard let window = view.window else { return }

            if let gesture, gesture.view === window { return }

            let gesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            window.addGestureRecognizer(gesture)
            self.gesture = gesture
        }

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            Keyboard.dismiss()
        }
    }
}

private final class PassthroughView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
}

extension KeyboardDismissRecognizer.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = touch.view else { return true }
        return !view.containsTextInputResponder()
    }
}

private extension UIView {
    func containsTextInputResponder() -> Bool {
        var current: UIView? = self
        while let candidate = current {
            if candidate is UITextField || candidate is UITextView { return true }
            current = candidate.superview
        }
        return false
    }
}
#endif
