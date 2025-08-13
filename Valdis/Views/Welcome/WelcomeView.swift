import SwiftUI

struct WelcomeView: View {
    @AppStorage(DefaultsKey.firstRun) private var firstRun: Bool = true

    var body: some View {
        VStack(spacing: 24) {
            Text("Добро пожаловать в Valdis")
                .font(.largeTitle).bold()
            Text("Погнали подключать ламу и собирать отряд.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Button {
                firstRun = false
            } label: {
                Text("Поехали")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 8)
        }
        .padding()
    }
}

#Preview { WelcomeView() }
