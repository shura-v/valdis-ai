//
//  SetupStep.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

enum SetupStep: Int, CaseIterable, Hashable {
    case general, server, llm, stt, tts, tools, about

    static func ordered() -> [SetupStep] {
        #if os(macOS)
            return [.general, .server, .llm, .stt, .tts, .tools]
        #else
            return [.general, .llm, .stt, .tts, .tools]
        #endif
    }

    static func settingsOrdered() -> [SetupStep] {
        #if os(macOS)
            return [.general, .server, .llm, .stt, .tts, .tools]
        #else
            return [.general, .llm, .stt, .tts, .tools, .about]
        #endif
    }
}
