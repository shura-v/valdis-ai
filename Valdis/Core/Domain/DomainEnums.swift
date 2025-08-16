//
//  DomainEnums.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

public enum Capability: String, Codable, Hashable, Sendable, CaseIterable {
    case llm, stt, tts
}

public enum ProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    case ollama, apple, whisper
}

public enum ConnectionType: String, Codable, Hashable, Sendable, CaseIterable {
    case local, remote, cloud
}
