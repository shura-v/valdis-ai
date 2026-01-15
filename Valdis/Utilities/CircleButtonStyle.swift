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
    var size: CGFloat
    var fontSize: CGFloat
    var fontWeight: Font.Weight?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: fontWeight ?? .semibold))
            .frame(width: size, height: size)
            .background(color)
            .clipShape(Circle())
            .foregroundColor(iconColor)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
