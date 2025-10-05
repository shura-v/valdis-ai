//
//  LLMStreamToken.swift
//  Valdis
//
//  Created by super on 31.08.2025.
//


public struct LLMStreamToken: Sendable { public let textChunk: String }
public enum LLMStreamEvent: Sendable {
    case token(LLMStreamToken)
    case done
}