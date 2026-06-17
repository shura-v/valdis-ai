import Foundation

enum WebSearchProviderKind: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case brave
    case searxng

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .brave:
            return "Brave Search API"
        case .searxng:
            return "SearXNG"
        }
    }
}

struct WebSearchSettings: Codable, Equatable, Sendable {
    var providerKind: WebSearchProviderKind
    var searxngBaseURL: String
    var searxngAuthMode: SearXNGAuthMode

    init(
        providerKind: WebSearchProviderKind = .brave,
        searxngBaseURL: String = "",
        searxngAuthMode: SearXNGAuthMode = .none
    ) {
        self.providerKind = providerKind
        self.searxngBaseURL = searxngBaseURL
        self.searxngAuthMode = searxngAuthMode
    }
}

enum SearXNGAuthMode: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case none
    case bearer

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none:
            return "None"
        case .bearer:
            return "Bearer token"
        }
    }
}

enum WebSearchKeychainRef {
    static func apiKey(for provider: WebSearchProviderKind) -> String {
        switch provider {
        case .brave:
            return "webSearch.brave.apiKey"
        case .searxng:
            return searxngBearerToken
        }
    }

    static let searxngBearerToken = "webSearch.searxng.bearerToken"
}
