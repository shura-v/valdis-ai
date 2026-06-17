import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

final class WebSearchClientTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.handler = nil
        super.tearDown()
    }

    func testBraveRequestUsesFixedEndpointAndSubscriptionToken() async throws {
        let capturedRequest = LockIsolated<URLRequest?>(nil)
        URLProtocolStub.handler = { request in
            capturedRequest.setValue(request)
            let data = """
            {
              "web": {
                "results": [
                  {
                    "title": "Valdis",
                    "url": "https://example.com/valdis",
                    "description": "A useful result",
                    "profile": { "name": "Example" },
                    "page_age": "2026-06-17"
                  }
                ]
              }
            }
            """.data(using: .utf8)!
            return (try Self.response(for: request, statusCode: 200), data)
        }

        let client = WebSearchClient.live(
            defaults: defaults(provider: .brave),
            secrets: SecretsClient(
                getSecret: { ref in
                    XCTAssertEqual(ref, WebSearchKeychainRef.apiKey(for: .brave))
                    return "brave-token"
                },
                hasSecret: { _ in true }
            ),
            session: stubSession()
        )

        let results = try await client.search(.init(query: "valdis search", resultLimit: 3))

        let request = try XCTUnwrap(capturedRequest.value)
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.url?.host, "api.search.brave.com")
        XCTAssertEqual(request.url?.path, "/res/v1/web/search")
        XCTAssertEqual(request.url?.queryValue("q"), "valdis search")
        XCTAssertEqual(request.url?.queryValue("count"), "3")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Subscription-Token"), "brave-token")
        XCTAssertEqual(results, [
            WebSearchResult(
                title: "Valdis",
                url: "https://example.com/valdis",
                snippet: "A useful result",
                source: "Example",
                date: "2026-06-17"
            )
        ])
    }

    func testSearXNGRequestUsesConfiguredBaseURLWithoutBearerHeaderForNoneAuth() async throws {
        let capturedRequest = LockIsolated<URLRequest?>(nil)
        URLProtocolStub.handler = { request in
            capturedRequest.setValue(request)
            let data = """
            {
              "results": [
                {
                  "title": "Result",
                  "url": "https://example.com/result",
                  "content": "SearXNG content",
                  "engine": "duckduckgo",
                  "publishedDate": "2026-06-16"
                }
              ]
            }
            """.data(using: .utf8)!
            return (try Self.response(for: request, statusCode: 200), data)
        }

        let client = WebSearchClient.live(
            defaults: defaults(
                provider: .searxng,
                searxngBaseURL: "https://search.example.com/ui/",
                searxngAuthMode: .none
            ),
            secrets: SecretsClient(
                getSecret: { _ in
                    XCTFail("SearXNG None auth should not read a bearer token")
                    return nil
                },
                hasSecret: { _ in false }
            ),
            session: stubSession()
        )

        let results = try await client.search(.init(query: "open web"))

        let request = try XCTUnwrap(capturedRequest.value)
        XCTAssertEqual(request.url?.absoluteString, "https://search.example.com/ui/search?q=open%20web&format=json")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(results.first?.source, "duckduckgo")
        XCTAssertEqual(results.first?.date, "2026-06-16")
    }

    func testSearXNGBearerHeaderAppearsOnlyWhenTokenExists() async throws {
        let capturedRequest = LockIsolated<URLRequest?>(nil)
        URLProtocolStub.handler = { request in
            capturedRequest.setValue(request)
            let data = #"{"results":[]}"#.data(using: .utf8)!
            return (try Self.response(for: request, statusCode: 200), data)
        }

        let client = WebSearchClient.live(
            defaults: defaults(
                provider: .searxng,
                searxngBaseURL: "https://search.example.com",
                searxngAuthMode: .bearer
            ),
            secrets: SecretsClient(
                getSecret: { ref in
                    XCTAssertEqual(ref, WebSearchKeychainRef.searxngBearerToken)
                    return "searxng-token"
                },
                hasSecret: { _ in true }
            ),
            session: stubSession()
        )

        _ = try await client.search(.init(query: "open web"))

        let request = try XCTUnwrap(capturedRequest.value)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer searxng-token")
    }

    func testMissingBraveKeyMapsToAPIKeyMissing() async {
        let client = WebSearchClient.live(
            defaults: defaults(provider: .brave),
            secrets: SecretsClient(
                getSecret: { _ in nil },
                hasSecret: { _ in false }
            ),
            session: stubSession()
        )

        do {
            _ = try await client.search(.init(query: "open web"))
            XCTFail("Expected missing Brave API key to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.apiKeyMissing))
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }
    }

    func testMissingSearXNGBearerTokenMapsToAPIKeyMissing() async {
        let client = WebSearchClient.live(
            defaults: defaults(
                provider: .searxng,
                searxngBaseURL: "https://search.example.com",
                searxngAuthMode: .bearer
            ),
            secrets: SecretsClient(
                getSecret: { _ in "   " },
                hasSecret: { _ in false }
            ),
            session: stubSession()
        )

        do {
            _ = try await client.search(.init(query: "open web"))
            XCTFail("Expected missing SearXNG bearer token to fail")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.apiKeyMissing))
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }
    }
}

private extension WebSearchClientTests {
    static func response(for request: URLRequest, statusCode: Int) throws -> HTTPURLResponse {
        try XCTUnwrap(
            HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: nil
            )
        )
    }

    func defaults(
        provider: WebSearchProviderKind,
        searxngBaseURL: String = "",
        searxngAuthMode: SearXNGAuthMode = .none
    ) -> DefaultsClient {
        var client = DefaultsClient.testValue
        client.getString = { key in
            switch key {
            case .webSearchProviderKind:
                provider.rawValue
            case .webSearchSearXNGBaseURL:
                searxngBaseURL
            case .webSearchSearXNGAuthMode:
                searxngAuthMode.rawValue
            default:
                nil
            }
        }
        return client
    }

    func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: configuration)
    }
}

private final class URLProtocolStub: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private extension URL {
    func queryValue(_ name: String) -> String? {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }
}
