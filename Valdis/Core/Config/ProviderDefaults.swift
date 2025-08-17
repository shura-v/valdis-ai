//
//  ProviderDefaults.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//


enum ProviderDefaults {
    enum LLM {
        enum Ollama {
            #if os(macOS)
            static let localBaseURL: String = "http://127.0.0.1:11434"
            #else
            // На iOS localhost обычно не доступен — оставим пусто,
            // чтобы юзер ввёл remote (или подставишь свой дефолт)
            static let localBaseURL: String = ""
            #endif
        }
    }
}
