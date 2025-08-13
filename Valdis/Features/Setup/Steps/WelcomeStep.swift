import SwiftUI

struct WelcomeStep: SetupStepView {
    @Binding var isValid: Bool
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }
    var body: some View {
        StepContainer {
            Text("Welcome").font(.largeTitle).bold()
        }
        .onAppear { isValid = true }
    }
}

#Preview { WelcomeStep(isValid: .constant(true)) }
