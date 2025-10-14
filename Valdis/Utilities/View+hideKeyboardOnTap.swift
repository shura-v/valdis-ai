//
//  View+hideKeyboardOnTap.swift
//  Valdis
//
//  Ultra‑minimal helper to dismiss keyboard on outside tap (iOS 17+)
//
#if os(iOS)
import SwiftUI
import UIKit

public extension View {
    func hideKeyboardOnTap() -> some View {
        simultaneousGesture(
            TapGesture().onEnded {
                DispatchQueue.main.async {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil,
                        from: nil,
                        for: nil
                    )
                }
            },
            including: .gesture
        )
    }
}
#endif
