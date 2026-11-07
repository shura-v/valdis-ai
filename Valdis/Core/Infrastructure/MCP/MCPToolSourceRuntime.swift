import MCP

actor MCPToolSourceRuntime {
    private let authorizationRegistry: MCPAuthorizationRegistry

    init(webAuthenticationClient: MCPWebAuthenticationClient) {
        self.authorizationRegistry = MCPAuthorizationRegistry { key in
            MCPAuthorizationContext(
                webAuthenticationClient: webAuthenticationClient,
                tokenStorage: MCPAuthorizationTokenStorage(reference: key.credentialReference)
            )
        }
    }

    init(authorizationRegistry: MCPAuthorizationRegistry) {
        self.authorizationRegistry = authorizationRegistry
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

    private func reconcileAuthorization(
        _ descriptors: [MCPToolSourceDescriptor]
    ) async {
        await authorizationRegistry.reconcile(
            successfullyLoadedDescriptors: descriptors
        )
    }

    private func inspect(
        _ descriptor: MCPToolSourceDescriptor
    ) async throws -> MCPToolSourceInspection {
        let result = try await performNonInteractive(descriptor) { authorizer in
            try await MCPToolSourceOperation.inspect(descriptor, authorizer: authorizer)
        }
        return inspection(from: result)
    }

    private func call(
        _ descriptor: MCPToolSourceDescriptor,
        toolName: String,
        arguments: [String: Value]
    ) async throws -> CallTool.Result {
        let result = try await performNonInteractive(descriptor) { authorizer in
            try await MCPToolSourceOperation.call(
                descriptor,
                toolName: toolName,
                arguments: arguments,
                authorizer: authorizer
            )
        }
        switch result {
        case .completed(let value, _):
            return value
        case .authorizationRequired:
            throw AppError(
                code: .mcp(.authorizationRequired),
                details: AppErrorDetails(["server": descriptor.serverName])
            )
        }
    }

    /// Runs one operation without opening a browser: a static `Authorization` header, a stored
    /// sign-in, or an unauthenticated attempt that reports when the server requires sign-in.
    private func performNonInteractive<Output: Sendable>(
        _ descriptor: MCPToolSourceDescriptor,
        _ operation: @Sendable ((any HTTPClientAuthorizer)?) async throws -> Output
    ) async throws -> MCPAuthorizationAttemptResult<Output> {
        if descriptor.config.hasStaticAuthorizationHeader {
            // The configured header authorizes every request; the source counts as signed in.
            return .completed(try await operation(nil), usedAuthorization: true)
        }

        if let context = await authorizationRegistry.existingContext(for: descriptor) {
            return try await context.perform(interaction: .nonInteractive) { authorizer in
                try await operation(authorizer)
            }
        }

        return try await MCPAuthorizationAttemptAuthorizer(authorizer: nil).perform { authorizer in
            try await operation(authorizer)
        }
    }

    private func signIn(
        _ descriptor: MCPToolSourceDescriptor
    ) async throws -> MCPToolSourceInspection {
        guard let context = await authorizationRegistry.context(for: descriptor) else {
            throw AppError(
                code: .mcp(.authorizationNotPrepared),
                details: AppErrorDetails(["server": descriptor.serverName])
            )
        }

        do {
            return try await inspect(
                descriptor,
                context: context,
                interaction: .interactive
            )
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }

            let appError = AppError.from(error)
            if appError.code == .mcp(.authorizationCancelled)
                || appError.code == .mcp(.authorizationCallbackMismatch)
            {
                await authorizationRegistry.signOut(for: descriptor)
            }
            throw appError
        }
    }

    private func signOut(_ descriptor: MCPToolSourceDescriptor) async {
        await authorizationRegistry.signOut(for: descriptor)
    }

    private func inspect(
        _ descriptor: MCPToolSourceDescriptor,
        context: MCPAuthorizationContext,
        interaction: MCPAuthorizationInteraction
    ) async throws -> MCPToolSourceInspection {
        let result = try await context.perform(interaction: interaction) { authorizer in
            try await MCPToolSourceOperation.inspect(
                descriptor,
                authorizer: authorizer
            )
        }
        return inspection(from: result)
    }

    private func inspection(
        from result: MCPAuthorizationAttemptResult<[Tool]>
    ) -> MCPToolSourceInspection {
        switch result {
        case .completed(let tools, let usedAuthorization):
            return .ready(
                tools: tools,
                access: usedAuthorization ? .signedIn : .public
            )
        case .authorizationRequired:
            return .authorizationRequired
        }
    }
}
