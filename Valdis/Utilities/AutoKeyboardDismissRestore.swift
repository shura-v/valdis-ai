//
//  AutoKeyboardDismissRestore.swift
//  Valdis
//
//  Created by super on 15.10.2025.
//

#if os(iOS)
    import SwiftUI
    import UIKit

    extension UIResponder {
        private static weak var _currentFirstResponder: UIResponder?

        fileprivate static func currentFirstResponder() -> UIResponder? {
            _currentFirstResponder = nil
            UIApplication.shared.sendAction(
                #selector(UIResponder._trapCurrentFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
            return _currentFirstResponder
        }

        @objc fileprivate func _trapCurrentFirstResponder() {
            UIResponder._currentFirstResponder = self
        }
    }

    /// Hides the keyboard on appear by resigning the current first responder,
    /// and restores it on disappear if there was one.
    private struct KeyboardSuspendRestoreModifier: ViewModifier {
        @State private var previousFirstResponder: UIResponder?
        @State private var hadFocus = false

        func body(content: Content) -> some View {
            content
                .onAppear {
                    if let current = UIResponder.currentFirstResponder() {
                        previousFirstResponder = current
                        hadFocus = true
                        current.resignFirstResponder()
                    } else {
                        hadFocus = false
                    }
                }
                .onDisappear {
                    guard hadFocus, let previous = previousFirstResponder else { return }
                    _ = previous.becomeFirstResponder()
                    previousFirstResponder = nil
                    hadFocus = false
                }
        }
    }

    extension View {
        /// For random input fields: hides the keyboard when this view appears and restores focus on disappear.
        func keyboardSuspendRestore() -> some View {
            modifier(KeyboardSuspendRestoreModifier())
        }
    }

    struct KeyboardSuspendRestore: View {
        var body: some View {
            Color.clear
                .keyboardSuspendRestore()
        }
    }

#endif
