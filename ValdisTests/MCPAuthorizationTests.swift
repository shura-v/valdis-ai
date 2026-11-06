import AuthenticationServices
import Foundation
import MCP
import XCTest

@testable import Valdis

@MainActor
final class MCPAuthorizationTests: XCTestCase {
    func testSharedWebAuthenticationUsesClaimedHTTPSCallbackContract() async throws {
        let authorizationURL = URL(string: "https://identity.example.com/authorize")!
        let callbackURL = URL(
            string: "https://valdis.app/oauth/callback?code=code&state=state"
        )!
        let presentedURL = LockedValue<URL?>(nil)
        let delegate = MCPAuthorizationFlowDelegate(
            webAuthenticationClient: MCPWebAuthenticationClient { url in
                presentedURL.set(url)
                return callbackURL
            }
        )
        delegate.setInteraction(.interactive)

        let returnedURL = try await delegate.presentAuthorizationURL(authorizationURL)
        let validatedURL = try MCPWebAuthenticationCallback.validate(returnedURL)

        XCTAssertEqual(presentedURL.get(), authorizationURL)
        XCTAssertEqual(validatedURL, callbackURL)
        XCTAssertEqual(MCPAuthorizationContext.redirectURI.scheme, "https")
        XCTAssertEqual(MCPAuthorizationContext.redirectURI.host, "valdis.app")
        XCTAssertEqual(MCPAuthorizationContext.redirectURI.path, "/oauth/callback")
        XCTAssertNil(MCPAuthorizationContext.redirectURI.port)

        let rejectedCallbacks = [
            URL(string: "http://127.0.0.1:8080/callback?code=code&state=state")!,
            URL(string: "valdis://oauth/callback?code=code&state=state")!,
            URL(string: "https://example.com/oauth/callback?code=code&state=state")!,
            URL(string: "https://valdis.app:8443/oauth/callback?code=code&state=state")!,
            URL(string: "https://valdis.app/oauth/other?code=code&state=state")!
        ]
        for rejectedCallback in rejectedCallbacks {
            do {
                _ = try MCPWebAuthenticationCallback.validate(rejectedCallback)
                XCTFail("Expected callback mismatch for \(rejectedCallback)")
            } catch let error as AppError {
                XCTAssertEqual(error.code, .mcp(.authorizationCallbackMismatch))
            } catch {
                XCTFail("Expected AppError, received \(error)")
            }
        }

        do {
            _ = try MCPWebAuthenticationCallback.validate(nil)
            XCTFail("Expected a missing callback error")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.authorizationCallbackMissing))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
    }

    func testWebAuthenticationErrorDistinguishesSystemFailureFromCancellation() {
        let failureReason = "The application is not associated with the callback domain."
        let associationFailure = NSError(
            domain: ASWebAuthenticationSessionError.errorDomain,
            code: ASWebAuthenticationSessionError.Code.canceledLogin.rawValue,
            userInfo: [NSLocalizedFailureReasonErrorKey: failureReason]
        )
        let cancellation = NSError(
            domain: ASWebAuthenticationSessionError.errorDomain,
            code: ASWebAuthenticationSessionError.Code.canceledLogin.rawValue
        )

        let associationAppError = MCPWebAuthenticationCallback.appError(
            for: associationFailure
        )
        XCTAssertEqual(
            associationAppError?.code,
            .mcp(.authorizationSessionStartFailed)
        )
        XCTAssertEqual(associationAppError?.underlying?.description, failureReason)
        XCTAssertEqual(
            MCPWebAuthenticationCallback.appError(for: cancellation)?.code,
            .mcp(.authorizationCancelled)
        )
    }

    func testNonInteractiveAuthorizationDoesNotPresentWebAuthentication() async {
        let didPresent = LockedValue(false)
        let delegate = MCPAuthorizationFlowDelegate(
            webAuthenticationClient: MCPWebAuthenticationClient { url in
                _ = url
                didPresent.set(true)
                return MCPWebAuthenticationCallback.redirectURI
            }
        )

        do {
            _ = try await delegate.presentAuthorizationURL(
                URL(string: "https://identity.example.com/authorize")!
            )
            XCTFail("Expected non-interactive authorization to stop before presentation")
        } catch {
            // Expected: only explicit Sign in switches the source context to interactive.
        }

        XCTAssertFalse(didPresent.get())
    }

    func testAuthorizationContextSerializesOneSourceAndKeepsSourcesIsolated() async throws {
        let webAuthenticationClient = MCPWebAuthenticationClient { url in url }
        let firstContext = makeAuthorizationContext(
            webAuthenticationClient: webAuthenticationClient
        )
        let secondContext = makeAuthorizationContext(
            webAuthenticationClient: webAuthenticationClient
        )
        let serializedGate = AuthorizationOperationGate()

        let firstTask = Task<MCPAuthorizationAttemptResult<String>, any Error> {
            try await firstContext.perform(interaction: .interactive) { _ in
                await serializedGate.run("first")
            }
        }
        try await waitUntil {
            await serializedGate.hasStarted(["first"])
        }

        let secondTask = Task<MCPAuthorizationAttemptResult<String>, any Error> {
            await serializedGate.submit("second")
            return try await firstContext.perform(interaction: .interactive) { _ in
                await serializedGate.run("second")
            }
        }
        try await waitUntil {
            await serializedGate.hasSubmitted(["second"])
        }

        let serializedStarts = await serializedGate.started()
        XCTAssertEqual(serializedStarts, ["first"])

        await serializedGate.release("first")
        _ = try await firstTask.value
        try await waitUntil {
            await serializedGate.hasStarted(["first", "second"])
        }
        await serializedGate.release("second")
        _ = try await secondTask.value

        let isolatedGate = AuthorizationOperationGate()
        let sourceATask = Task<MCPAuthorizationAttemptResult<String>, any Error> {
            try await firstContext.perform(interaction: .interactive) { _ in
                await isolatedGate.run("source-a")
            }
        }
        let sourceBTask = Task<MCPAuthorizationAttemptResult<String>, any Error> {
            try await secondContext.perform(interaction: .interactive) { _ in
                await isolatedGate.run("source-b")
            }
        }

        try await waitUntil {
            await isolatedGate.hasStarted(["source-a", "source-b"])
        }
        let isolatedStarts = await isolatedGate.started()
        XCTAssertEqual(Set(isolatedStarts), Set(["source-a", "source-b"]))

        await isolatedGate.release("source-a")
        await isolatedGate.release("source-b")
        _ = try await sourceATask.value
        _ = try await sourceBTask.value
    }

    func testAuthorizationContextRetainsDynamicRegistrationAuthorizer() async throws {
        let authorizer = RetainedRegistrationAuthorizer()
        let factoryCalls = LockedValue(0)
        let context = MCPAuthorizationContext(
            webAuthenticationClient: MCPWebAuthenticationClient { url in url },
            tokenStorage: makeUnusedTokenStorage(),
            makeAuthorizer: { _, _ in
                factoryCalls.withValue { $0 += 1 }
                return authorizer
            }
        )
        let endpoint = URL(string: "https://mcp.example.com")!
        let session = URLSession(configuration: .ephemeral)

        _ = try await context.perform(interaction: .interactive) { attempt in
            try await attempt.prepareAuthorization(for: endpoint, session: session)
            return "first"
        }
        _ = try await context.perform(interaction: .interactive) { attempt in
            try await attempt.prepareAuthorization(for: endpoint, session: session)
            return "second"
        }

        let snapshot = authorizer.snapshot()
        XCTAssertEqual(factoryCalls.get(), 1)
        XCTAssertEqual(snapshot.prepareCalls, 2)
        XCTAssertEqual(snapshot.dynamicRegistrationCalls, 1)
    }

    func testCancelledRuntimeSignInPreservesAuthorizationContext() async throws {
        let fixture = makeRegistryFixture()
        let registry = fixture.makeRegistry()
        let descriptor = makeRemoteDescriptor(
            serverName: "cancelled",
            url: "https://cancelled.example.com"
        )
        let createdContext = await registry.context(for: descriptor)
        let context = try XCTUnwrap(createdContext)
        let storage = try XCTUnwrap(fixture.storage(serverName: "cancelled"))
        let authorizer = try XCTUnwrap(fixture.authorizer(serverName: "cancelled"))
        storage.save(makeAccessToken(value: "retained-token"))

        _ = try await context.perform(interaction: .interactive) { attempt in
            try await attempt.prepareAuthorization(
                for: URL(string: "https://cancelled.example.com")!,
                session: URLSession(configuration: .ephemeral)
            )
        }
        let authorizerSnapshot = authorizer.snapshot()
        let gate = AuthorizationOperationGate()
        let client = MCPToolSourceRuntime(authorizationRegistry: registry).client
        let signInTask = Task<MCPToolSourceInspection, any Error> {
            _ = await gate.run("sign-in")
            return try await client.signIn(descriptor)
        }

        try await waitUntil {
            await gate.hasStarted(["sign-in"])
        }
        signInTask.cancel()
        await gate.release("sign-in")

        do {
            _ = try await signInTask.value
            XCTFail("Expected sign-in cancellation")
        } catch is CancellationError {
            // Expected: effect cancellation is not a browser authorization cancellation.
        }

        let retainedContext = await registry.existingContext(for: descriptor)
        XCTAssertTrue(retainedContext === context)
        XCTAssertEqual(storage.load()?.value, "retained-token")
        XCTAssertEqual(authorizer.snapshot(), authorizerSnapshot)
    }

    func testRegistrySignOutInvalidatesOnlySelectedSource() async throws {
        let fixture = makeRegistryFixture()
        let registry = fixture.makeRegistry()
        let firstDescriptor = makeRemoteDescriptor(
            serverName: "first",
            url: "https://first.example.com"
        )
        let secondDescriptor = makeRemoteDescriptor(
            serverName: "second",
            url: "https://second.example.com"
        )
        let createdFirstContext = await registry.context(for: firstDescriptor)
        let createdSecondContext = await registry.context(for: secondDescriptor)
        _ = try XCTUnwrap(createdFirstContext)
        let secondContext = try XCTUnwrap(createdSecondContext)
        let firstStorage = try XCTUnwrap(fixture.storage(serverName: "first"))
        let secondStorage = try XCTUnwrap(fixture.storage(serverName: "second"))
        firstStorage.save(makeAccessToken(value: "first-token"))
        secondStorage.save(makeAccessToken(value: "second-token"))

        await registry.signOut(for: firstDescriptor)
        firstStorage.save(makeAccessToken(value: "late-first-token"))

        let existingFirstContext = await registry.existingContext(for: firstDescriptor)
        let existingSecondContext = await registry.existingContext(for: secondDescriptor)
        XCTAssertNil(existingFirstContext)
        XCTAssertTrue(existingSecondContext === secondContext)
        XCTAssertNil(firstStorage.load())
        XCTAssertEqual(secondStorage.load()?.value, "second-token")
    }

    func testRegistryReconciliationPreservesUnchangedAndInvalidatesRemovedOrChanged() async throws {
        let fixture = makeRegistryFixture()
        let registry = fixture.makeRegistry()
        let unchangedDescriptor = makeRemoteDescriptor(
            serverName: "unchanged",
            url: "https://unchanged.example.com"
        )
        let removedDescriptor = makeRemoteDescriptor(
            serverName: "removed",
            url: "https://removed.example.com"
        )
        let changedDescriptor = makeRemoteDescriptor(
            serverName: "changed",
            url: "https://old.example.com"
        )
        let replacementDescriptor = makeRemoteDescriptor(
            serverName: "changed",
            url: "https://new.example.com"
        )
        let createdUnchangedContext = await registry.context(for: unchangedDescriptor)
        let createdRemovedContext = await registry.context(for: removedDescriptor)
        let createdChangedContext = await registry.context(for: changedDescriptor)
        let unchangedContext = try XCTUnwrap(createdUnchangedContext)
        _ = try XCTUnwrap(createdRemovedContext)
        _ = try XCTUnwrap(createdChangedContext)
        let unchangedStorage = try XCTUnwrap(fixture.storage(serverName: "unchanged"))
        let removedStorage = try XCTUnwrap(fixture.storage(serverName: "removed"))
        let changedStorage = try XCTUnwrap(fixture.storage(serverName: "changed"))
        unchangedStorage.save(makeAccessToken(value: "unchanged-token"))
        removedStorage.save(makeAccessToken(value: "removed-token"))
        changedStorage.save(makeAccessToken(value: "changed-token"))

        await registry.reconcile(
            successfullyLoadedDescriptors: [unchangedDescriptor, replacementDescriptor]
        )

        let currentUnchangedContext = await registry.existingContext(
            for: unchangedDescriptor
        )
        let currentRemovedContext = await registry.existingContext(for: removedDescriptor)
        let currentChangedContext = await registry.existingContext(for: replacementDescriptor)
        XCTAssertTrue(currentUnchangedContext === unchangedContext)
        XCTAssertNil(currentRemovedContext)
        XCTAssertNil(currentChangedContext)
        XCTAssertEqual(unchangedStorage.load()?.value, "unchanged-token")
        XCTAssertNil(removedStorage.load())
        XCTAssertNil(changedStorage.load())
    }

    func testTokenStoragePersistsCredentialsAcrossInstancesUntilInvalidated() throws {
        let descriptor = makeRemoteDescriptor(
            serverName: "keychain-\(UUID().uuidString)",
            url: "https://keychain.example.com"
        )
        let key = try XCTUnwrap(MCPAuthorizationSourceKey(descriptor))
        let storage = MCPAuthorizationTokenStorage(reference: key.credentialReference)
        addTeardownBlock { storage.invalidate() }

        storage.save(makeAccessToken(value: "stored-token", clientID: "registered-client"))

        let relaunchedStorage = MCPAuthorizationTokenStorage(reference: key.credentialReference)
        let restoredToken = relaunchedStorage.load()
        XCTAssertEqual(restoredToken?.value, "stored-token")
        XCTAssertEqual(restoredToken?.clientID, "registered-client")

        relaunchedStorage.invalidate()
        relaunchedStorage.save(makeAccessToken(value: "late-token"))

        XCTAssertNil(relaunchedStorage.load())
        XCTAssertNil(
            MCPAuthorizationTokenStorage(reference: key.credentialReference).load()
        )
    }

    func testCredentialReferenceChangesWithAuthorizationRelevantDefinition() throws {
        let original = try XCTUnwrap(MCPAuthorizationSourceKey(
            makeRemoteDescriptor(serverName: "source", url: "https://old.example.com")
        ))
        let sameDefinition = try XCTUnwrap(MCPAuthorizationSourceKey(
            makeRemoteDescriptor(serverName: "source", url: "https://old.example.com")
        ))
        let changedURL = try XCTUnwrap(MCPAuthorizationSourceKey(
            makeRemoteDescriptor(serverName: "source", url: "https://new.example.com")
        ))
        let changedHeaders = try XCTUnwrap(MCPAuthorizationSourceKey(
            MCPToolSourceDescriptor(
                serverName: "source",
                config: MCPRemoteServerConfig(
                    url: URL(string: "https://old.example.com")!,
                    headers: ["X-Tenant": "other"]
                )
            )
        ))

        XCTAssertTrue(original.credentialReference.hasPrefix("mcp.oauth.source."))
        XCTAssertEqual(original.credentialReference, sameDefinition.credentialReference)
        XCTAssertNotEqual(original.credentialReference, changedURL.credentialReference)
        XCTAssertNotEqual(original.credentialReference, changedHeaders.credentialReference)
    }

    func testRegistryRestoresStoredCredentialsAfterRelaunch() async throws {
        let fixture = makeRegistryFixture()
        let descriptor = makeRemoteDescriptor(
            serverName: "restored",
            url: "https://restored.example.com"
        )
        let publicDescriptor = makeRemoteDescriptor(
            serverName: "public",
            url: "https://public.example.com"
        )
        let firstLaunchContext = await fixture.makeRegistry().context(for: descriptor)
        _ = try XCTUnwrap(firstLaunchContext)
        try XCTUnwrap(fixture.storage(serverName: "restored"))
            .save(makeAccessToken(value: "stored-token", clientID: "registered-client"))

        let relaunchedRegistry = fixture.makeRegistry()
        let restoredContext = await relaunchedRegistry.existingContext(for: descriptor)
        let repeatedContext = await relaunchedRegistry.existingContext(for: descriptor)
        let publicContext = await relaunchedRegistry.existingContext(for: publicDescriptor)

        let restored = try XCTUnwrap(restoredContext)
        XCTAssertTrue(repeatedContext === restored)
        XCTAssertNil(publicContext)
        let restoredStorage = try XCTUnwrap(fixture.storage(serverName: "restored"))
        XCTAssertEqual(
            MCPAuthorizationContext.authentication(restoredFrom: restoredStorage),
            .none(clientID: "registered-client")
        )
    }

    func testRegistrySignOutDeletesCredentialsStoredByEarlierLaunch() async throws {
        let fixture = makeRegistryFixture()
        let descriptor = makeRemoteDescriptor(
            serverName: "signed-in",
            url: "https://signed-in.example.com"
        )
        let firstLaunchContext = await fixture.makeRegistry().context(for: descriptor)
        _ = try XCTUnwrap(firstLaunchContext)
        try XCTUnwrap(fixture.storage(serverName: "signed-in"))
            .save(makeAccessToken(value: "stored-token"))

        let relaunchedRegistry = fixture.makeRegistry()
        await relaunchedRegistry.signOut(for: descriptor)

        XCTAssertNil(try fixture.storedToken(for: descriptor))
        let restoredContext = await relaunchedRegistry.existingContext(for: descriptor)
        XCTAssertNil(restoredContext)
    }

    func testRegistryReconciliationDeletesRestoredCredentialsOnDefinitionChange() async throws {
        let fixture = makeRegistryFixture()
        let descriptor = makeRemoteDescriptor(
            serverName: "changed",
            url: "https://old.example.com"
        )
        let replacementDescriptor = makeRemoteDescriptor(
            serverName: "changed",
            url: "https://new.example.com"
        )
        let firstLaunchContext = await fixture.makeRegistry().context(for: descriptor)
        _ = try XCTUnwrap(firstLaunchContext)
        try XCTUnwrap(fixture.storage(serverName: "changed"))
            .save(makeAccessToken(value: "old-definition-token"))
        let relaunchedRegistry = fixture.makeRegistry()
        let restoredContext = await relaunchedRegistry.existingContext(for: descriptor)
        _ = try XCTUnwrap(restoredContext)

        await relaunchedRegistry.reconcile(
            successfullyLoadedDescriptors: [replacementDescriptor]
        )

        XCTAssertNil(try fixture.storedToken(for: descriptor))
        let replacementContext = await relaunchedRegistry.existingContext(
            for: replacementDescriptor
        )
        XCTAssertNil(replacementContext)
    }

    private func makeRegistryFixture() -> AuthorizationRegistryFixture {
        let fixture = AuthorizationRegistryFixture()
        addTeardownBlock { fixture.deleteStoredCredentials() }
        return fixture
    }
}

private actor AuthorizationOperationGate {
    private var submittedLabels: Set<String> = []
    private var startedLabels: [String] = []
    private var releaseContinuations: [String: CheckedContinuation<Void, Never>] = [:]

    func submit(_ label: String) {
        submittedLabels.insert(label)
    }

    func run(_ label: String) async -> String {
        startedLabels.append(label)
        await withCheckedContinuation { continuation in
            releaseContinuations[label] = continuation
        }
        return label
    }

    func hasSubmitted(_ labels: Set<String>) -> Bool {
        labels.isSubset(of: submittedLabels)
    }

    func hasStarted(_ labels: Set<String>) -> Bool {
        labels.isSubset(of: Set(startedLabels))
    }

    func release(_ label: String) {
        releaseContinuations.removeValue(forKey: label)?.resume()
    }

    func started() -> [String] {
        startedLabels
    }
}

private struct AuthorizationTestTimeout: Error, Sendable {}

private func waitUntil(
    _ condition: @escaping @Sendable () async -> Bool
) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            while await condition() == false {
                try Task.checkCancellation()
                await Task.yield()
            }
        }
        group.addTask {
            try await Task.sleep(for: .seconds(1))
            throw AuthorizationTestTimeout()
        }

        do {
            _ = try await group.next()
            group.cancelAll()
        } catch {
            group.cancelAll()
            throw error
        }
    }
}

private final class RetainedRegistrationAuthorizer: HTTPClientAuthorizer,
    @unchecked Sendable
{
    struct Snapshot: Equatable, Sendable {
        var prepareCalls = 0
        var dynamicRegistrationCalls = 0
        var hasDynamicRegistration = false
    }

    private let state = LockedValue(Snapshot())

    var maxAuthorizationAttempts: Int { 1 }

    func validateEndpointSecurity(for endpoint: URL) throws {
        _ = endpoint
    }

    func authorizationHeader(for endpoint: URL) -> String? {
        _ = endpoint
        return nil
    }

    func handleChallenge(
        statusCode: Int,
        headers: [String: String],
        endpoint: URL,
        operationKey: String?,
        session: URLSession
    ) async throws -> Bool {
        _ = statusCode
        _ = headers
        _ = endpoint
        _ = operationKey
        _ = session
        return false
    }

    func prepareAuthorization(for endpoint: URL, session: URLSession) async throws {
        _ = endpoint
        _ = session
        state.withValue { state in
            state.prepareCalls += 1
            guard state.hasDynamicRegistration == false else { return }
            state.hasDynamicRegistration = true
            state.dynamicRegistrationCalls += 1
        }
    }

    func snapshot() -> Snapshot {
        state.get()
    }
}

private final class AuthorizationRegistryFixture: @unchecked Sendable {
    private let namespace = UUID().uuidString

    private func makeStorage(for key: MCPAuthorizationSourceKey) -> MCPAuthorizationTokenStorage {
        MCPAuthorizationTokenStorage(
            reference: "test.\(namespace).\(key.credentialReference)"
        )
    }
    private let storages = LockedValue<[String: MCPAuthorizationTokenStorage]>([:])
    private let authorizers = LockedValue<[String: RetainedRegistrationAuthorizer]>([:])

    func makeRegistry() -> MCPAuthorizationRegistry {
        MCPAuthorizationRegistry { key in
            let storage = self.makeStorage(for: key)
            let authorizer = RetainedRegistrationAuthorizer()
            self.storages.withValue { $0[key.serverName] = storage }
            self.authorizers.withValue { $0[key.serverName] = authorizer }
            return MCPAuthorizationContext(
                webAuthenticationClient: MCPWebAuthenticationClient { url in url },
                tokenStorage: storage,
                makeAuthorizer: { _, _ in authorizer }
            )
        }
    }

    func storage(serverName: String) -> MCPAuthorizationTokenStorage? {
        storages.get()[serverName]
    }

    /// Reads the Keychain through a fresh storage instance, as a relaunched app would.
    func storedToken(for descriptor: MCPToolSourceDescriptor) throws -> OAuthAccessToken? {
        let key = try XCTUnwrap(MCPAuthorizationSourceKey(descriptor))
        return makeStorage(for: key).load()
    }

    func deleteStoredCredentials() {
        storages.get().values.forEach { $0.invalidate() }
    }

    func authorizer(serverName: String) -> RetainedRegistrationAuthorizer? {
        authorizers.get()[serverName]
    }
}

private func makeAuthorizationContext(
    webAuthenticationClient: MCPWebAuthenticationClient
) -> MCPAuthorizationContext {
    MCPAuthorizationContext(
        webAuthenticationClient: webAuthenticationClient,
        tokenStorage: makeUnusedTokenStorage(),
        makeAuthorizer: { _, _ in RetainedRegistrationAuthorizer() }
    )
}

/// Storage for contexts whose fake authorizer never touches tokens.
private func makeUnusedTokenStorage() -> MCPAuthorizationTokenStorage {
    MCPAuthorizationTokenStorage(reference: "test.unused.\(UUID().uuidString)")
}

private func makeRemoteDescriptor(
    serverName: String,
    url: String
) -> MCPToolSourceDescriptor {
    MCPToolSourceDescriptor(
        serverName: serverName,
        config: MCPRemoteServerConfig(url: URL(string: url)!)
    )
}

private func makeAccessToken(value: String, clientID: String? = nil) -> OAuthAccessToken {
    OAuthAccessToken(
        value: value,
        tokenType: "Bearer",
        expiresAt: nil,
        scopes: [],
        authorizationServer: nil,
        refreshToken: nil,
        clientID: clientID
    )
}
