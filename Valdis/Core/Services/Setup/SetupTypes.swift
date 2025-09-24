//
//  SetupTypes.swift
//  Valdis
//
//  Created by super on 24.09.2025.
//

enum SetupPhase { case idle, probing, saving, ready, error }

struct SetupHint: Equatable {
    enum Kind { case info, warn }
    let kind: Kind
    let message: String
}

struct SetupStatus: Equatable {
    var phase: SetupPhase = .idle
    var isBusy: Bool = false
    var isValid: Bool = false
    var errorMessage: String? = nil
    var hints: [SetupHint] = []
}
