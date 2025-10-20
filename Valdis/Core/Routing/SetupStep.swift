//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//


enum SetupStep: Int, CaseIterable, Hashable {
    case server, llm, stt, tts

    static func ordered(withRealtimeServer: Bool) -> [SetupStep] {
        if withRealtimeServer {
            return Array(Self.allCases)
        }
        return [.llm, .stt, .tts]
    }
}
