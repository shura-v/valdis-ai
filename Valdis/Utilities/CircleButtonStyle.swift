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
