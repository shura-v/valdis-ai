//
//  GlassButton.swift
//  Valdis
//
//  Created by super on 15.10.2025.
//


import SwiftUI

struct GlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            content
                .buttonStyle(.glassProminent)
        } else {
            content
                .buttonStyle(.borderedProminent)
        }
    }
}
