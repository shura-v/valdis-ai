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
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea(.all, edges: .all)
                    .onTapGesture {
                        Keyboard.dismiss()
                    }
            }
    }
}
#endif
