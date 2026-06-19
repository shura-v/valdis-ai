import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct WebSearchRequest: Equatable, Sendable {
    let query: String
    let resultLimit: Int
    let settingsOverride: WebSearchSettings?
    let secretOverrides: [String: String]

    init(
        query: String,
        resultLimit: Int = 5,
        settingsOverride: WebSearchSettings? = nil,
        secretOverrides: [String: String] = [:]
    ) {
        self.query = query
        self.resultLimit = resultLimit
        self.settingsOverride = settingsOverride
        self.secretOverrides = secretOverrides
    }
}

struct WebSearchResult: Equatable, Sendable {
    let title: String
    let url: String
    let snippet: String
    let source: String?
    let date: String?
}

struct WebSearchClient: Sendable {
    var search: @Sendable (_ request: WebSearchRequest) async throws -> [WebSearchResult]
}

extension WebSearchClient {
    static let unimplemented = Self(
        search: { request in
            XCTFail("WebSearchClient.search(\(request.query)) is unimplemented")
            throw CancellationError()
        }
    )

    static func live(
        defaults: DefaultsClient = .live(),
        secrets: SecretsClient = .live(),
        session: URLSession = .shared
    ) -> Self {
        Self(
            search: { request in
                let settings = request.settingsOverride ?? currentSettings(defaults: defaults)

                do {
                    switch settings.providerKind {
                    case .brave:
                        let token = try await requiredSecret(
                            WebSearchKeychainRef.apiKey(for: .brave),
                            provider: settings.providerKind,
                            request: request,
                            secrets: secrets
                        )
                        return try await braveSearch(request, token: token, session: session)
                    case .searxng:
                        let token: String?
                        switch settings.searxngAuthMode {
                        case .none:
                            token = nil
                        case .bearer:
                            token = try await requiredSecret(
                                WebSearchKeychainRef.searxngBearerToken,
                                provider: settings.providerKind,
                                request: request,
                                secrets: secrets
                            )
                        }
                        return try await searxngSearch(
                            request,
                            baseURLString: settings.searxngBaseURL,
                            bearerToken: token,
                            session: session
                        )
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw AppError.from(error)
                }
            }
        )
    }
}

private extension WebSearchClient {
    static let braveEndpoint = URL(string: "https://api.search.brave.com/res/v1/web/search")!

    static func braveSearch(
        _ request: WebSearchRequest,
        token: String,
        session: URLSession
    ) async throws -> [WebSearchResult] {
        guard var components = URLComponents(url: braveEndpoint, resolvingAgainstBaseURL: false) else {
            throw AppError(code: .provider(.invalidBaseURL))
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: request.query),
            URLQueryItem(name: "count", value: String(sanitizedLimit(request.resultLimit)))
        ]
        guard let url = components.url else {
            throw AppError(code: .provider(.invalidBaseURL))
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue(token, forHTTPHeaderField: "X-Subscription-Token")

        let data = try await data(for: urlRequest, session: session)
        do {
            return try JSONDecoder().decode(BraveSearchResponse.self, from: data).normalizedResults
        } catch {
            throw decodingAppError(error, provider: .brave)
        }
    }

    static func searxngSearch(
        _ request: WebSearchRequest,
        baseURLString: String,
        bearerToken: String?,
        session: URLSession
    ) async throws -> [WebSearchResult] {
        let trimmedBaseURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: trimmedBaseURL),
              var components = URLComponents(
                url: baseURL.appendingPathComponent("search"),
                resolvingAgainstBaseURL: false
              ),
              components.scheme?.isEmpty == false,
              components.host?.isEmpty == false
        else {
            throw AppError(
                code: .provider(.invalidBaseURL),
                details: AppErrorDetails([
                    "provider": WebSearchProviderKind.searxng.rawValue
                ])
            )
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: request.query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url else {
            throw AppError(code: .provider(.invalidBaseURL))
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearerToken {
            urlRequest.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }

        let data = try await data(for: urlRequest, session: session)
        do {
            let response = try JSONDecoder().decode(SearXNGSearchResponse.self, from: data)
            return Array(response.normalizedResults.prefix(sanitizedLimit(request.resultLimit)))
        } catch {
            throw decodingAppError(error, provider: .searxng)
        }
    }

    static func data(for request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError(code: .provider(.invalidResponse))
        }
        guard (200..<300).contains(http.statusCode) else {
            var appError = AppError.fromStatusCode(http.statusCode)
            appError.details = AppErrorDetails([
                "status_code": String(http.statusCode)
            ])
            throw appError
        }
        return data
    }

    static func sanitizedLimit(_ limit: Int) -> Int {
        min(max(limit, 1), 10)
    }

    static func currentSettings(defaults: DefaultsClient) -> WebSearchSettings {
        let providerKind = defaults.getString(.webSearchProviderKind)
            .flatMap(WebSearchProviderKind.init(rawValue:)) ?? .brave
        return WebSearchSettings(
            providerKind: providerKind,
            searxngBaseURL: defaults.getString(.webSearchSearXNGBaseURL) ?? "",
            searxngAuthMode: defaults.getString(.webSearchSearXNGAuthMode)
                .flatMap(SearXNGAuthMode.init(rawValue:)) ?? .none
        )
    }

    static func requiredSecret(
        _ keychainRef: String,
        provider: WebSearchProviderKind,
        request: WebSearchRequest,
        secrets: SecretsClient
    ) async throws -> String {
        let secret: String?
        if let override = request.secretOverrides[keychainRef] {
            secret = override
        } else {
            secret = try await secrets.getSecret(keychainRef)
        }
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, trimmed.isEmpty == false else {
            throw AppError(
                code: .provider(.apiKeyMissing),
                details: AppErrorDetails([
                    "provider": provider.rawValue,
                    "provider_error": "missing_api_key"
                ])
            )
        }
        return trimmed
    }

    static func decodingAppError(_ error: Error, provider: WebSearchProviderKind) -> AppError {
        AppError(
            code: .provider(.invalidResponse),
            details: AppErrorDetails([
                "provider": provider.rawValue,
                "provider_error": "response_decoding_failed",
                "reason": "\(error)"
            ])
        )
    }
}

private struct BraveSearchResponse: Decodable {
    var web: BraveWebResults?

    var normalizedResults: [WebSearchResult] {
        web?.results.map(\.normalizedResult) ?? []
    }
}

private struct BraveWebResults: Decodable {
    var results: [BraveWebResult]
}

private struct BraveWebResult: Decodable {
    var title: String
    var url: String
    var description: String?
    var profile: BraveResultProfile?
    var pageAge: String?

    enum CodingKeys: String, CodingKey {
        case title
        case url
        case description
        case profile
        case pageAge = "page_age"
    }

    var normalizedResult: WebSearchResult {
        WebSearchResult(
            title: title,
            url: url,
            snippet: description ?? "",
            source: profile?.name,
            date: pageAge
        )
    }
}

private struct BraveResultProfile: Decodable {
    var name: String?
}

private struct SearXNGSearchResponse: Decodable {
    var results: [SearXNGResult]

    var normalizedResults: [WebSearchResult] {
        results.map(\.normalizedResult)
    }
}

private struct SearXNGResult: Decodable {
    var title: String
    var url: String
    var content: String?
    var engine: String?
    var publishedDate: String?

    var normalizedResult: WebSearchResult {
        WebSearchResult(
            title: title,
            url: url,
            snippet: content ?? "",
            source: engine,
            date: publishedDate
        )
    }
}

private enum WebSearchClientKey: DependencyKey {
    static let liveValue = WebSearchClient.live()
    static let testValue = WebSearchClient.unimplemented
    static let previewValue = WebSearchClient.unimplemented
}

extension DependencyValues {
    var webSearchClient: WebSearchClient {
        get { self[WebSearchClientKey.self] }
        set { self[WebSearchClientKey.self] = newValue }
    }
}
