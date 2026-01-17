//
//  Family.swift
//  Valdis
//
//  Created by super on 18.01.2026.
//

import SwiftUI

struct Family: View {
    var maxHeight: CGFloat = 320
    var shadowColor: Color = .black.opacity(0.3)
    var shadowWidth: CGFloat = 500

    var body: some View {
        ZStack(alignment: .bottom) {
            Ellipse()
                .fill(shadowColor)
                .frame(height: 24)
                .frame(maxWidth: shadowWidth)
                .blur(radius: 12)
                .offset(y: 0)
            
            Image("Family")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: maxHeight)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityHidden(true)
        }
    }
}
