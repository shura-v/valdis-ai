//
//  View+hideKeyboardOnTap.swift
//  Valdis
//
//  Wraps the SwiftUI hierarchy in a hosting controller that installs a
//  tap recogniser calling `view.endEditing(true)` so the keyboard dismisses
//  when tapping outside of controls.
//
#if os(iOS)
import SwiftUI
import UIKit

public extension View {
    func hideKeyboardOnTap() -> some View {
        HideKeyboardHosting(rootView: self)
    }
}

private struct HideKeyboardHosting<Content: View>: UIViewControllerRepresentable {
    let rootView: Content

    func makeUIViewController(context: Context) -> HostingController<Content> {
        HostingController(rootView: rootView)
    }

    func updateUIViewController(_ controller: HostingController<Content>, context: Context) {
        controller.rootView = rootView
    }
}

@MainActor
private final class HostingController<Content: View>: UIHostingController<Content>, UIGestureRecognizerDelegate {
    override init(rootView: Content) {
        super.init(rootView: rootView)
    }

    @MainActor @available(*, unavailable)
    required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let tapGesture = UITapGestureRecognizer(target: view, action: #selector(UIView.endEditing))
        tapGesture.cancelsTouchesInView = false
        tapGesture.delegate = self
        view.addGestureRecognizer(tapGesture)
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
#endif
