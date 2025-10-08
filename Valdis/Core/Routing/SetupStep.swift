//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//


enum SetupStep: Int, CaseIterable, Hashable {
    case server, provider, model, stt, tts

    static func ordered(usingLocalRealtimeServer: Bool) -> [SetupStep] {
        var steps = Array(Self.allCases)
        if !usingLocalRealtimeServer {
            steps.removeAll(where: { $0 == .provider })
        }
        return steps
    }
}
