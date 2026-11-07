import Dependencies
import MCP

struct MCPToolSourceClient: Sendable {
    var reconcileAuthorization: @Sendable ([MCPToolSourceDescriptor]) async -> Void
    var inspect: @Sendable (MCPToolSourceDescriptor) async throws -> MCPToolSourceInspection
    var signIn: @Sendable (MCPToolSourceDescriptor) async throws -> MCPToolSourceInspection
    var signOut: @Sendable (MCPToolSourceDescriptor) async -> Void
    /// Calls one tool with the source's stored sign-in; never opens a browser.
    var call: @Sendable (
        _ descriptor: MCPToolSourceDescriptor,
        _ toolName: String,
        _ arguments: [String: Value]
    ) async throws -> CallTool.Result
}

extension MCPToolSourceClient {
    static func live(
        webAuthenticationClient: MCPWebAuthenticationClient = .live
    ) -> Self {
        MCPToolSourceRuntime(
            webAuthenticationClient: webAuthenticationClient
        ).client
    }

    static let noop = Self.test()

    static func test(
        reconcileAuthorization: @escaping @Sendable ([MCPToolSourceDescriptor]) async -> Void = { _ in },
        inspect: @escaping @Sendable (MCPToolSourceDescriptor) async throws -> MCPToolSourceInspection = { _ in
            .ready(tools: [], access: .public)
        },
        signIn: @escaping @Sendable (MCPToolSourceDescriptor) async throws -> MCPToolSourceInspection = { _ in
            .ready(tools: [], access: .signedIn)
        },
        signOut: @escaping @Sendable (MCPToolSourceDescriptor) async -> Void = { _ in },
        call: @escaping @Sendable (
            MCPToolSourceDescriptor,
            String,
            [String: Value]
        ) async throws -> CallTool.Result = { _, _, _ in CallTool.Result() }
    ) -> Self {
        Self(
            reconcileAuthorization: reconcileAuthorization,
            inspect: inspect,
            signIn: signIn,
            signOut: signOut,
            call: call
        )
    }
}

extension MCPToolSourceClient {
    actor TestSpy {
        enum Invocation: Equatable, Sendable {
            case reconcileAuthorization([MCPToolSourceDescriptor])
            case inspect(MCPToolSourceDescriptor)
            case signIn(MCPToolSourceDescriptor)
            case signOut(MCPToolSourceDescriptor)
            case call(MCPToolSourceDescriptor, toolName: String, arguments: [String: Value])
        }

        private let implementation: MCPToolSourceClient
        private var invocations: [Invocation] = []

        init(implementation: MCPToolSourceClient = .noop) {
            self.implementation = implementation
        }

        nonisolated var client: MCPToolSourceClient {
            MCPToolSourceClient(
                reconcileAuthorization: { descriptors in
                    await self.reconcileAuthorization(descriptors)
                },
                inspect: { descriptor in
                    try await self.inspect(descriptor)
                },
                signIn: { descriptor in
                    try await self.signIn(descriptor)
                },
                signOut: { descriptor in
                    await self.signOut(descriptor)
                },
                call: { descriptor, toolName, arguments in
                    try await self.call(descriptor, toolName: toolName, arguments: arguments)
                }
            )
        }

        func recordedInvocations() -> [Invocation] {
            invocations
        }

        private func reconcileAuthorization(
            _ descriptors: [MCPToolSourceDescriptor]
        ) async {
            invocations.append(.reconcileAuthorization(descriptors))
            let operation = implementation.reconcileAuthorization
            await operation(descriptors)
        }

        private func inspect(
            _ descriptor: MCPToolSourceDescriptor
        ) async throws -> MCPToolSourceInspection {
            invocations.append(.inspect(descriptor))
            let operation = implementation.inspect
            return try await operation(descriptor)
        }

        private func signIn(
            _ descriptor: MCPToolSourceDescriptor
        ) async throws -> MCPToolSourceInspection {
            invocations.append(.signIn(descriptor))
            let operation = implementation.signIn
            return try await operation(descriptor)
        }

        private func signOut(_ descriptor: MCPToolSourceDescriptor) async {
            invocations.append(.signOut(descriptor))
            let operation = implementation.signOut
            await operation(descriptor)
        }

        private func call(
            _ descriptor: MCPToolSourceDescriptor,
            toolName: String,
            arguments: [String: Value]
        ) async throws -> CallTool.Result {
            invocations.append(.call(descriptor, toolName: toolName, arguments: arguments))
            let operation = implementation.call
            return try await operation(descriptor, toolName, arguments)
        }
    }
}

private enum MCPToolSourceClientKey: DependencyKey {
    static let liveValue = MCPToolSourceClient.live()
    static let testValue = MCPToolSourceClient.noop
    static let previewValue = MCPToolSourceClient.noop
}

extension DependencyValues {
    var mcpToolSourceClient: MCPToolSourceClient {
        get { self[MCPToolSourceClientKey.self] }
        set { self[MCPToolSourceClientKey.self] = newValue }
    }
}
