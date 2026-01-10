//
//  AnotherWavyBackground.swift
//  Valdis
//
//  Created by Alexander Vlasov on 10. 1. 2026..
//

import SwiftUI

struct AnotherWavyBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var waveHeightFraction: CGFloat = 0.3
    var backgroundShadeIntensity: Double = 0.0

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { proxy in
                let waveHeight = proxy.size.height * waveHeightFraction
                ZStack {
                    movingGradient(time: time)
                        .ignoresSafeArea()
                    themeShade
                    VStack {
                        Spacer()
                        waves(time: time)
                            .frame(height: waveHeight)
                    }
                    .ignoresSafeArea()
                }
            }
        }
    }

    private func movingGradient(time: TimeInterval) -> some View {
        let x = 0.5 + 0.5 * sin(time / 5)
        let y = 0.5 + 0.5 * cos(time / 7)
        return LinearGradient(
            colors: [
                Color(red: 0x0D / 255, green: 0x1E / 255, blue: 0x37 / 255),
                Color(red: 0x16 / 255, green: 0x32 / 255, blue: 0x4C / 255),
                Color(red: 0x29 / 255, green: 0x47 / 255, blue: 0x6F / 255),
                Color(red: 0x4C / 255, green: 0x63 / 255, blue: 0xA1 / 255),
                Color(red: 0x6B / 255, green: 0x75 / 255, blue: 0xE7 / 255),
                Color(red: 0x71 / 255, green: 0x93 / 255, blue: 0xF2 / 255),
                Color(red: 0x87 / 255, green: 0xB5 / 255, blue: 0xF4 / 255),
                Color(red: 0xA6 / 255, green: 0xD5 / 255, blue: 0xF8 / 255)
            ],
            startPoint: UnitPoint(x: x, y: 0),
            endPoint: UnitPoint(x: 1 - y, y: 1)
        )
    }

    private func waves(time: TimeInterval) -> some View {
        ZStack {
            waveShape(
                amplitude: 12,
                speed: 0.5,
                phase: time,
                opacity: 0.25
            )
            waveShape(
                amplitude: 14,
                speed: -0.3,
                phase: time + 2,
                opacity: 0.25,
                verticalOffset: -10
            )
            waveShape(
                amplitude: 16,
                speed: -0.2,
                phase: time + 4,
                opacity: 0.35,
                verticalOffset: -20
            )
        }
    }

    private func waveShape(
        amplitude: CGFloat,
        speed: Double,
        phase: Double,
        opacity: Double,
        verticalOffset: CGFloat = 0
    ) -> some View {
        Canvas { context, size in
            var path = Path()
            let baselineY = size.height * 0.32 + verticalOffset
            path.move(to: .init(x: 0, y: baselineY))
            let wavelength = size.width / 1.5
            for x in stride(from: 0, through: size.width, by: 2) {
                let relative = x / wavelength
                let y = baselineY - amplitude * CGFloat(sin(relative + phase * speed))
                path.addLine(to: .init(x: x, y: y))
            }
            path.addLine(to: .init(x: size.width, y: size.height))
            path.addLine(to: .init(x: 0, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(.white.opacity(opacity)))
        }
    }

    private var themeShade: some View {
        let shade: Color
        switch colorScheme {
        case .dark:
            shade = .black.opacity(backgroundShadeIntensity)
        case .light:
            shade = .white.opacity(backgroundShadeIntensity)
        @unknown default:
            shade = .black.opacity(backgroundShadeIntensity)
        }
        return shade
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
