#if os(macOS)
import Foundation
import MCP
import XCTest

@testable import Valdis

final class MCPAuthorizationCoordinatorTests: XCTestCase {
    func testExplicitSignInOpensBrowserAndReturnsLoopbackCallback() async throws {
        let openedURL = LockedValue<URL?>(nil)
        let coordinator = MCPAuthorizationCoordinator(
            callbackTimeout: .seconds(2),
            openURL: { url in
                openedURL.set(url)
                return true
            }
        )
        let redirectURL = try await coordinator.prepareSignIn()
        let authorizationURL = URL(string: "https://identity.example.com/authorize")!

        let callbackTask = Task<URL, any Error> {
            try await coordinator.presentAuthorizationURL(authorizationURL)
        }

        var callbackComponents = try XCTUnwrap(
            URLComponents(url: redirectURL, resolvingAgainstBaseURL: false)
        )
        callbackComponents.queryItems = [
            URLQueryItem(name: "code", value: "authorization-code"),
            URLQueryItem(name: "state", value: "expected-state")
        ]
        let callbackRequestURL = try XCTUnwrap(callbackComponents.url)
        let (_, response) = try await URLSession.shared.data(from: callbackRequestURL)
        let callbackURL = try await callbackTask.value

        XCTAssertEqual(redirectURL.scheme, "http")
        XCTAssertEqual(redirectURL.host, "127.0.0.1")
        XCTAssertEqual(redirectURL.path, "/callback")
        XCTAssertNotNil(redirectURL.port)
        XCTAssertEqual(openedURL.get(), authorizationURL)
        XCTAssertEqual(callbackURL, callbackRequestURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    func testAuthorizationRequiresExplicitSignInPreparation() async {
        let coordinator = MCPAuthorizationCoordinator(openURL: { _ in true })

        do {
            _ = try await coordinator.presentAuthorizationURL(
                URL(string: "https://identity.example.com/authorize")!
            )
            XCTFail("Expected authorization to require explicit preparation")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.authorizationNotPrepared))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
    }

    func testAuthorizationCallbackTimeoutSurfacesAppError() async throws {
        let coordinator = MCPAuthorizationCoordinator(
            callbackTimeout: .milliseconds(50),
            openURL: { _ in true }
        )
        _ = try await coordinator.prepareSignIn()

        do {
            _ = try await coordinator.presentAuthorizationURL(
                URL(string: "https://identity.example.com/authorize")!
            )
            XCTFail("Expected authorization callback to time out")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.authorizationCallbackTimedOut))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
    }

    func testSignOutClearsTokenAndPreparedCallback() async throws {
        let tokenStorage = InMemoryTokenStorage()
        tokenStorage.save(
            OAuthAccessToken(
                value: "access-token",
                tokenType: "Bearer",
                expiresAt: nil,
                scopes: [],
                authorizationServer: nil,
                refreshToken: nil
            )
        )
        let coordinator = MCPAuthorizationCoordinator(
            tokenStorage: tokenStorage,
            openURL: { _ in true }
        )
        let authorizationStorage = await coordinator.tokenStorageForAuthorization()
        _ = try await coordinator.prepareSignIn()

        await coordinator.signOut()
        authorizationStorage.save(
            OAuthAccessToken(
                value: "late-access-token",
                tokenType: "Bearer",
                expiresAt: nil,
                scopes: [],
                authorizationServer: nil,
                refreshToken: nil
            )
        )

        XCTAssertNil(tokenStorage.load())
        XCTAssertNil(authorizationStorage.load())
        let currentStorage = await coordinator.tokenStorageForAuthorization()
        XCTAssertNil(currentStorage.load())
        do {
            _ = try await coordinator.presentAuthorizationURL(
                URL(string: "https://identity.example.com/authorize")!
            )
            XCTFail("Expected sign-out to cancel prepared authorization")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .mcp(.authorizationNotPrepared))
        } catch {
            XCTFail("Expected AppError, received \(error)")
        }
    }
}
#endif
