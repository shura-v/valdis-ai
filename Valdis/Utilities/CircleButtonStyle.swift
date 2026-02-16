//
//  CircleButtonStyle.swift
//  Valdis
//
//  Created by super on 18.11.2025.
//
import SwiftUI

struct CircleButtonStyle: ButtonStyle {
    enum Size {
        case small
        case large
    }

    var color: Color? = nil
    var tint: TintShapeStyle? = nil
    var material: Material? = nil
    var iconColor: Color = .primary
    var size: Size = .large

    var width: CGFloat {
        switch size {
        case .large:
            #if os(iOS)
                return 60
            #else
                return 42
            #endif
        case .small:
            #if os(iOS)
                return 42
            #else
                return 32
            #endif
        }
    }

    var iconSize: CGFloat {
        switch size {
        case .large:
            #if os(macOS)
                return 18
            #else
                return 24
            #endif
        case .small:
            #if os(iOS)
                return 20
            #else
                return 16
            #endif
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: iconSize, weight: .semibold))
            .frame(width: width, height: width)
            .background(color)
            .material(material)
            .clipShape(.circle)
            .contentShape(.circle)
            .tint(tint)
            .foregroundColor(iconColor)
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct RectangleButtonStyle: ButtonStyle {
    enum Size {
        case small
        case large
    }

    var color: Color = .clear
    var hoverColor: Color = .gray.opacity(0.2)
    var pressedColor: Color = .gray.opacity(0.3)
    var iconColor: Color = .primary
    var size: Size = .small
    var cornerRadius: CGFloat = 10

    private var buttonSize: CGFloat {
        switch size {
        case .large:
            #if os(iOS)
                return 44
            #else
                return 36
            #endif
        case .small:
            #if os(iOS)
                return 36
            #else
                return 28
            #endif
        }
    }

    private var iconSize: CGFloat {
        switch size {
        case .large:
            #if os(iOS)
                return 18
            #else
                return 16
            #endif
        case .small:
            #if os(iOS)
                return 16
            #else
                return 14
            #endif
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        RectangleButtonStyleBody(
            configuration: configuration,
            color: color,
            hoverColor: hoverColor,
            pressedColor: pressedColor,
            iconColor: iconColor,
            buttonSize: buttonSize,
            iconSize: iconSize,
            cornerRadius: cornerRadius
        )
    }
}

private struct RectangleButtonStyleBody: View {
    let configuration: RectangleButtonStyle.Configuration
    let color: Color
    let hoverColor: Color
    let pressedColor: Color
    let iconColor: Color
    let buttonSize: CGFloat
    let iconSize: CGFloat
    let cornerRadius: CGFloat

    #if os(macOS)
        @State private var isHovered = false
    #endif

    var body: some View {
        configuration.label
            .font(.system(size: iconSize, weight: .semibold))
            .frame(width: buttonSize, height: buttonSize)
            .foregroundStyle(iconColor)
            .background(backgroundColor)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            #if os(macOS)
                .onHover { isHovered = $0 }
            #endif
    }

    private var backgroundColor: Color {
        if configuration.isPressed {
            return pressedColor
        }
        #if os(macOS)
            if isHovered {
                return hoverColor
            }
        #endif
        return color
    }
}

extension View {
    @ViewBuilder
    fileprivate func material(_ material: Material?) -> some View {
        if let material {
            self.background(material)
        } else {
            self
        }
    }
}
