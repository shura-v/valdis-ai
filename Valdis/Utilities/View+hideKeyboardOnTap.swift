//
//  View+hideKeyboardOnTap.swift
//  Valdis
//
//  Minimal keyboard dismiss helper: when the keyboard is visible,
//  a window-level tap recognizer dismisses it on background taps.
//  Taps that start on text inputs are ignored so focus isn't lost.
//

#if os(iOS)
import SwiftUI
import Combine


public extension View {
    func hideKeyboardOnTap() -> some View {
        self.onTapGesture {
            Keyboard.dismiss()
        }
    }
}
#endif
