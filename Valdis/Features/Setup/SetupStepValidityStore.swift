//
//  SetupStepValidityStore.swift
//  Valdis
//
//  Created by ChatGPT on 23. 3. 2026..
//

import SwiftUI

/// Tracks the validation state for each setup step so different flows can share progress.
@MainActor
final class SetupStepValidityStore: ObservableObject {
    @Published private(set) var validity: [SetupStep: Bool]

    init(defaultValidity: Bool = false) {
        validity = Dictionary(uniqueKeysWithValues: SetupStep.allCases.map { ($0, defaultValidity) })
    }

    /// Returns whether the provided step is currently valid.
    func isStepValid(_ step: SetupStep) -> Bool {
        validity[step] ?? false
    }

    /// Updates the validity flag for a given step.
    func setStep(_ step: SetupStep, isValid: Bool) {
        guard validity[step] != isValid else { return }
        validity[step] = isValid
    }

    /// Produces a binding that can be passed into setup views.
    func binding(for step: SetupStep) -> Binding<Bool> {
        Binding(
            get: { self.isStepValid(step) },
            set: { self.setStep(step, isValid: $0) }
        )
    }
}
