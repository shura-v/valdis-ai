import SwiftUI

struct WelcomeView: SetupStepView {
    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }
    var body: some View {
        SetupContainerView {
            Text("Welcome").font(.largeTitle).bold()
        }
        .onAppear { isValid = true }
    }
}

#Preview { WelcomeView(isValid: .constant(true)) }
