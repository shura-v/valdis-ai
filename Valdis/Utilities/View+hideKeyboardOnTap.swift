//
//  View+hideKeyboardOnTap.swift
//  Valdis
//
//  Shows a transparent overlay when the keyboard is visible so a tap
//  outside dismisses it.
//

#if os(iOS)
import Combine
import SwiftUI

public extension View {
    func hideKeyboardOnTap() -> some View {
        modifier(HideKeyboardOnTapModifier())
    }
}

private struct HideKeyboardOnTapModifier: ViewModifier {
    @State private var isKeyboardVisible = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                if isKeyboardVisible {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea(.all, edges: .all)
                        .onTapGesture {
                            Keyboard.dismiss()
                        }
                }
            }
            .onReceive(keyboardWillShow) { _ in
                isKeyboardVisible = true
            }
            .onReceive(keyboardWillHide) { _ in
                isKeyboardVisible = false
            }
    }

    private var keyboardWillShow: AnyPublisher<Notification, Never> {
        NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillShowNotification)
            .eraseToAnyPublisher()
    }

    private var keyboardWillHide: AnyPublisher<Notification, Never> {
        NotificationCenter.default
            .publisher(for: UIResponder.keyboardWillHideNotification)
            .eraseToAnyPublisher()
    }
}
#endif
