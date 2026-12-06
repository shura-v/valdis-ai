import Dependencies
import Foundation
import IssueReporting

struct ClientToolCatalogClient: Sendable {
    var snapshot: @Sendable (
        _ enabledLocalToolIDs: [String],
        _ webSearchEnabled: Bool
    ) async -> [ToolDefinitionDTO]
    var observeChanges: @Sendable () -> AsyncStream<Void>
}

extension ClientToolCatalogClient {
    static let unimplemented = Self(
        snapshot: { _, _ in
            reportIssue("ClientToolCatalogClient.snapshot is unimplemented")
            return []
        },
        observeChanges: {
            reportIssue("ClientToolCatalogClient.observeChanges is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    static func live(
        defaults: DefaultsClient = .live(),
        secrets: SecretsClient = .live(),
        invalidation: ClientToolCatalogInvalidationClient = .live,
        locationAuthorization: LocationAuthorizationClient = .live
    ) -> Self {
        Self(
            snapshot: { enabledLocalToolIDs, webSearchEnabled in
                let providerKind = defaults.getString(.webSearchProviderKind)
                    .flatMap(WebSearchProviderKind.init(rawValue:))
                    ?? .brave
                let searxngAuthMode = defaults.getString(.webSearchSearXNGAuthMode)
                    .flatMap(SearXNGAuthMode.init(rawValue:))
                    ?? .none
                let context = ToolAvailabilityContext(
                    locationAuthorizationStatus: await locationAuthorization.current(),
                    webSearch: WebSearchToolAvailabilityContext(
                        providerKind: providerKind,
                        searxngBaseURL: defaults.getString(.webSearchSearXNGBaseURL) ?? "",
                        searxngAuthMode: searxngAuthMode,
                        hasBraveAPIKey: await secrets.hasSecret(
                            WebSearchKeychainRef.apiKey(for: .brave)
                        ),
                        hasSearXNGBearerToken: await secrets.hasSecret(
                            WebSearchKeychainRef.searxngBearerToken
                        )
                    )
                )
                let instructionContext = ToolSystemInstructionContext(
                    systemLanguageIdentifier: Locale.preferredLanguages.first ?? Locale.current.identifier
                )
                return ClientToolDefinitionCatalog.snapshot(
                    enabledLocalToolIDs: enabledLocalToolIDs,
                    webSearchEnabled: webSearchEnabled,
                    availabilityContext: context,
                    systemInstructionContext: instructionContext
                )
            },
            observeChanges: {
                let statuses = locationAuthorization.observe()
                return AsyncStream { continuation in
                    let tasks = [
                        Task<Void, Never> {
                            for await _ in statuses {
                                guard Task.isCancelled == false else { break }
                                continuation.yield(())
                            }
                        },
                        Task<Void, Never> {
                            for await _ in defaults.observeString(.webSearchProviderKind) {
                                guard Task.isCancelled == false else { break }
                                continuation.yield(())
                            }
                        },
                        Task<Void, Never> {
                            for await _ in defaults.observeString(.webSearchSearXNGBaseURL) {
                                guard Task.isCancelled == false else { break }
                                continuation.yield(())
                            }
                        },
                        Task<Void, Never> {
                            for await _ in defaults.observeString(.webSearchSearXNGAuthMode) {
                                guard Task.isCancelled == false else { break }
                                continuation.yield(())
                            }
                        },
                        Task<Void, Never> {
                            for await _ in invalidation.observe() {
                                guard Task.isCancelled == false else { break }
                                continuation.yield(())
                            }
                        }
                    ]
                    continuation.onTermination = { _ in
                        tasks.forEach { $0.cancel() }
                    }
                }
            }
        )
    }

    static let testValue = Self(
        snapshot: { enabledLocalToolIDs, webSearchEnabled in
            ClientToolDefinitionCatalog.snapshot(
                enabledLocalToolIDs: enabledLocalToolIDs,
                webSearchEnabled: webSearchEnabled,
                availabilityContext: ToolAvailabilityContext(
                    locationAuthorizationStatus: .authorized
                ),
                systemInstructionContext: ToolSystemInstructionContext(
                    systemLanguageIdentifier: "en"
                )
            )
        },
        observeChanges: {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
    )
}

private enum ClientToolCatalogClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = ClientToolCatalogClient.live()
    static let testValue = ClientToolCatalogClient.testValue
    static let previewValue = ClientToolCatalogClient.testValue
}

extension DependencyValues {
    var clientToolCatalog: ClientToolCatalogClient {
        get { self[ClientToolCatalogClientKey.self] }
        set { self[ClientToolCatalogClientKey.self] = newValue }
    }
}
