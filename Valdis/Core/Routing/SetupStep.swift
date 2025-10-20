//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

enum SetupStep: Int, CaseIterable, Hashable {
    case server, llm, stt, tts

    static func ordered() -> [SetupStep] {
        #if os(macOS)
            return Array(Self.allCases)
        #else
            return [.llm, .stt, .tts]
        #endif
    }
}
