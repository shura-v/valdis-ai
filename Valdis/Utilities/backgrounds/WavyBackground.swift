//
//  WavyBackground.swift
//  Valdis
//
//  Created by Alexander Vlasov on 10. 1. 2026..
//

import SwiftUI

struct WavyBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var backgroundShadeIntensity: Double = 0.1
    var waveSpeedMultiplier: Double = 0.25
    var waveHeightFactor: CGFloat = 1.0

    private let gradientStops: [Gradient.Stop] = [
        .init(
            color: Color(red: 101 / 255.0, green: 0 / 255.0, blue: 94 / 255.0, opacity: 1),
            location: 0.03
        ),
        .init(
            color: Color(red: 60 / 255.0, green: 120 / 255.0, blue: 235 / 255.0, opacity: 1),
            location: 0.38
        ),
        .init(
            color: Color(red: 48 / 255.0, green: 190 / 255.0, blue: 255 / 255.0, opacity: 1),
            location: 0.68
        ),
        .init(
            color: Color(red: 255 / 255.0, green: 25 / 255.0, blue: 25 / 255.0, opacity: 1),
            location: 0.98
        )
    ]

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let progress = loopingProgress(time: time, cycle: 15)
            ZStack {
                animatedGradient(progress: progress)

                VStack {
                    Spacer()
                    waveStack(time: time)
                        .frame(height: 280 * waveHeightFactor)
                        .scaleEffect(x: 2.0, y: 1, anchor: .bottom)
                }

                themeShade
            }
        }
        .allowsHitTesting(false)
    }

    private func animatedGradient(progress: Double) -> some View {
        let offset = 0.45 * sin(progress * 2 * .pi)
        return LinearGradient(
            gradient: Gradient(stops: gradientStops),
            startPoint: .init(x: -0.5 + offset, y: -0.5 + offset),
            endPoint: .init(x: 1.5 - offset, y: 1.5 - offset)
        )
        .rotationEffect(.degrees(-45))
        .scaleEffect(2.6)
    }

    private func waveStack(time: TimeInterval) -> some View {
        ZStack {
            wave(
                time: time,
                amplitude: 90,
                duration: 10,
                direction: 1,
                opacity: 0.45,
                verticalOffset: -5
            )
            wave(
                time: time,
                amplitude: 105,
                duration: 18,
                direction: -1,
                opacity: 0.55,
                verticalOffset: -20
            )
            wave(
                time: time,
                amplitude: 120,
                duration: 20,
                direction: -1,
                opacity: 0.65,
                verticalOffset: -35
            )
        }
    }

    private func wave(
        time: TimeInterval,
        amplitude: CGFloat,
        duration: TimeInterval,
        direction: Double,
        opacity: Double,
        verticalOffset: CGFloat
    ) -> some View {
        Canvas { context, size in
            var path = Path()
            let baseline = size.height * 0.38 + verticalOffset
            let wavelength = size.width / 0.95
            let phase = direction * waveSpeedMultiplier * (2 * .pi / duration) * time
            path.move(to: .init(x: 0, y: baseline))
            for x in stride(from: 0, through: size.width, by: 2) {
                let relative = x / wavelength
                let y = baseline - amplitude * CGFloat(sin(relative + phase))
                path.addLine(to: .init(x: x, y: y))
            }
            path.addLine(to: .init(x: size.width, y: size.height))
            path.addLine(to: .init(x: 0, y: size.height))
            path.closeSubpath()
            context.fill(path, with: .color(.white.opacity(opacity)))
        }
    }

    private func loopingProgress(time: TimeInterval, cycle: TimeInterval) -> Double {
        let t = (time.truncatingRemainder(dividingBy: cycle)) / cycle
        if t < 0.5 {
            return t * 2
        } else {
            return (1 - t) * 2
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
