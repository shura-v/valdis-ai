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
            VStack(spacing: 20) {
                VStack(spacing: 16) {
                    Text("Welcome to \(AppEnvironment.shared.appName)")
                        .font(.system(size: 24, weight: .semibold))

                    ZStack(alignment: .bottom) {
                        Ellipse()
                            .fill(.black.opacity(0.1))
                            .frame(height: 28)
                            .frame(maxWidth: 500)
                            .blur(radius: 6)
                            .offset(y: 8)

                        Image("Family")
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 300)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .accessibilityHidden(true)
                    }

                    Button(action: { store.send(.startInitialSetup) }) {
                        Text("Start Setup")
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
            .padding(.bottom, 48)
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
        }
//        .background(.white.opacity(0.2))
    }
}
