//
//  CircleButtonStyle.swift
//  Valdis
//
//  Created by super on 18.11.2025.
//
import SwiftUI

struct CircleButtonStyle: ButtonStyle {
    var color: Color? = nil
    var iconColor: Color = .white

    var size: CGFloat {
        #if os(macOS)
            return 48
        #else
            return 64
        #endif
    }

    var fontSize: CGFloat {
        #if os(macOS)
            return 18
        #else
            return 24
        #endif
    }
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .frame(width: size, height: size)
            .background(color)
            .clipShape(Circle())
            .foregroundColor(iconColor)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
