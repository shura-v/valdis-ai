import SwiftUI

private struct ListeningPulseModifier: ViewModifier {
    let isActive: Bool
    let period: TimeInterval = 0.9

    func body(content: Content) -> some View {
        Group {
            if isActive {
                TimelineView(.animation) { context in
                    let phase = pulsePhase(at: context.date)
                    let scale = 1 + (0.16 * phase)
                    content
                        .scaleEffect(scale)
                }
            } else {
                content
            }
        }
    }

    private func pulsePhase(at date: Date) -> Double {
        let t = date.timeIntervalSinceReferenceDate
        let angle = (t / period) * 2 * Double.pi
        return (sin(angle) + 1) / 2
    }
}

extension View {
    func listeningPulse(isActive: Bool) -> some View {
        modifier(ListeningPulseModifier(isActive: isActive))
    }
}
