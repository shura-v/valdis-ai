import ComposableArchitecture
import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            WavyBackground(
                backgroundShadeIntensity: 0,
                waveHeightFactor: 1.0
            )
            .ignoresSafeArea(edges: .bottom)
            .opacity(0.5)

            VStack(spacing: 16) {
                Text("Welcome to \(AppEnvironment.shared.appName)")
                    .font(.system(size: 32, weight: .semibold))

                VStack(spacing: 16) {
                    Family(
                        maxHeight: 479,
                        shadowColor: .white.opacity(0.6)
                    )

                    Button(action: { store.send(.startInitialSetup) }) {
                        Text("Get started")
                            .font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 28)
                            .padding(.vertical, 14)
                            .background(.white)
                            .foregroundStyle(Color(red: 0x0D / 255, green: 0x5E / 255, blue: 0xA7 / 255))
                            .clipShape(Capsule())
                            .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.white)
            .padding(.vertical, 42)
            .padding(.horizontal, 24)
        }
        #if os(macOS)
            .ignoresSafeArea(edges: .top)
        #endif
    }
}
