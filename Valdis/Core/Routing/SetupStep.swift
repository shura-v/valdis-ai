//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

enum SetupStep: Int, CaseIterable, Hashable {
    case server, llm, stt, tts, tools, about

    static func ordered() -> [SetupStep] {
        #if os(macOS)
            return [.server, .llm, .stt, .tts, .tools]
        #else
            return [.llm, .stt, .tts, .tools]
        #endif
    }

    static func settingsOrdered() -> [SetupStep] {
        #if os(macOS)
            return [.server, .llm, .stt, .tts, .tools]
        #else
            return [.llm, .stt, .tts, .tools, .about]
        #endif
    }
}
