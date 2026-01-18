//
//  Family.swift
//  Valdis
//
//  Created by super on 18.01.2026.
//


import SwiftUI

private struct SizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize { .zero }
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

struct Family: View {
    var maxHeight: CGFloat = 320
    var shadowColor: Color = .black.opacity(0.22)
    var shadowExtraWidth: CGFloat = 60
    @State private var imageSize: CGSize = .zero

    var body: some View {
        ZStack(alignment: .bottom) {
            Image("Family")
                .resizable()
                .scaledToFit()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .preference(key: SizePreferenceKey.self, value: proxy.size)
                    }
                )
                .background(alignment: .bottom) {
                    Ellipse()
                        .fill(shadowColor)
                        .frame(height: 28)
                        .frame(width: imageSize.width > 0 ? (imageSize.width + shadowExtraWidth) : nil)
                        .blur(radius: 12)
                        .offset(y: 4)
                }
                .frame(maxHeight: maxHeight)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityHidden(true)
        }
        .onPreferenceChange(SizePreferenceKey.self) { newSize in
            imageSize = newSize
        }
    }
}
