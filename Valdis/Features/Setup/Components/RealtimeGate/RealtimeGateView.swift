//
//  RealtimeGateView.swift
//  Valdis
//
//  Created by super on 06.10.2025.
//


import SwiftUI


struct RealtimeGateView<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
    }
}
