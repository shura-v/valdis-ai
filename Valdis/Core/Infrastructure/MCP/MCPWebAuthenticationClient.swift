import AuthenticationServices
import Foundation

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct MCPWebAuthenticationClient: Sendable {
    var authenticate: @MainActor @Sendable (URL) async throws -> URL
}

enum MCPWebAuthenticationCallback {
    static let host = "valdis.app"
    static let path = "/oauth/callback"
    static let redirectURI = URL(string: "https://\(host)\(path)")!

    static func validate(_ url: URL?) throws -> URL {
        guard let url else {
            throw AppError(code: .mcp(.authorizationCallbackMissing))
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https",
            components.host?.lowercased() == host,
            components.port == nil,
            components.user == nil,
            components.password == nil,
            components.path == path,
            components.fragment == nil
        else {
            throw AppError(code: .mcp(.authorizationCallbackMismatch))
        }
        return url
    }

    static func appError(for error: (any Error)?) -> AppError? {
        guard let error else { return nil }

        let nsError = error as NSError
        let failureReason = nsError.localizedFailureReason?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFailureReason = failureReason?.isEmpty == false
        let isUserCancellation =
            (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            && hasFailureReason == false

        var appError = AppError.from(error)
        appError.code = isUserCancellation
            ? .mcp(.authorizationCancelled)
            : .mcp(.authorizationSessionStartFailed)
        if let failureReason, failureReason.isEmpty == false {
            appError.underlying?.description = failureReason
        }
        return appError
    }
}

extension MCPWebAuthenticationClient {
    static let live = Self { url in
        guard let anchor = MCPWebAuthenticationPresentationAnchor.current else {
            throw AppError(code: .mcp(.authorizationSessionStartFailed))
        }

        let operation = MCPWebAuthenticationOperation(anchor: anchor)
        return try await operation.start(url: url)
    }
}

@MainActor
private final class MCPWebAuthenticationOperation: NSObject,
    ASWebAuthenticationPresentationContextProviding
{
    private let anchor: ASPresentationAnchor
    private var continuation: CheckedContinuation<URL, any Error>?
    private var session: ASWebAuthenticationSession?

    init(anchor: ASPresentationAnchor) {
        self.anchor = anchor
    }

    func start(url: URL) async throws -> URL {
        guard Task.isCancelled == false else {
            throw AppError(code: .mcp(.authorizationCancelled))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation

                let session = ASWebAuthenticationSession(
                    url: url,
                    callback: .https(
                        host: MCPWebAuthenticationCallback.host,
                        path: MCPWebAuthenticationCallback.path
                    )
                ) { @Sendable [weak self] callbackURL, error in
                    let appError = MCPWebAuthenticationCallback.appError(for: error)
                    Task { @MainActor in
                        self?.complete(
                            callbackURL: callbackURL,
                            appError: appError
                        )
                    }
                }
                self.session = session
                session.presentationContextProvider = self

                guard session.start() else {
                    finish(
                        with: .failure(
                            AppError(code: .mcp(.authorizationSessionStartFailed))
                        )
                    )
                    return
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }
    }

    func presentationAnchor(
        for session: ASWebAuthenticationSession
    ) -> ASPresentationAnchor {
        anchor
    }

    private func complete(
        callbackURL: URL?,
        appError: AppError?
    ) {
        if let appError {
            finish(with: .failure(appError))
            return
        }

        do {
            finish(
                with: .success(
                    try MCPWebAuthenticationCallback.validate(callbackURL)
                )
            )
        } catch {
            finish(with: .failure(error))
        }
    }

    private func cancel() {
        session?.cancel()
        finish(with: .failure(AppError(code: .mcp(.authorizationCancelled))))
    }

    private func finish(with result: Result<URL, any Error>) {
        guard let continuation else { return }

        self.continuation = nil
        session = nil
        continuation.resume(with: result)
    }
}

@MainActor
private enum MCPWebAuthenticationPresentationAnchor {
    static var current: ASPresentationAnchor? {
        #if os(macOS)
        NSApplication.shared.keyWindow
            ?? NSApplication.shared.mainWindow
            ?? NSApplication.shared.windows.first(where: \.isVisible)
        #elseif os(iOS)
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow)
            ?? windows.first(where: { $0.isHidden == false })
        #else
        nil
        #endif
    }
}
