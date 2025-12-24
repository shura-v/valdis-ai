//
//  GlassButton.swift
//  Valdis
//
//  Created by super on 15.10.2025.
//


import SwiftUI

struct GlassButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.glassProminent)
    }
}
