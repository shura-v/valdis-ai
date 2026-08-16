import MCP

actor MCPToolSourceRuntime {
    private let authorizationRegistry: MCPAuthorizationRegistry

    init(webAuthenticationClient: MCPWebAuthenticationClient) {
        self.authorizationRegistry = MCPAuthorizationRegistry { _ in
            MCPAuthorizationContext(webAuthenticationClient: webAuthenticationClient)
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
        switch descriptor.config {
        case .local:
            let tools = try await MCPToolSourceOperation.inspect(descriptor)
            return .ready(tools: tools, access: .public)

        case .remote(let remoteConfig):
            if remoteConfig.hasStaticAuthorizationHeader {
                let tools = try await MCPToolSourceOperation.inspect(descriptor)
                return .ready(tools: tools, access: .signedIn)
            }

            if let context = await authorizationRegistry.existingContext(for: descriptor) {
                return try await inspect(
                    descriptor,
                    context: context,
                    interaction: .nonInteractive
                )
            }

            let attempt = MCPAuthorizationAttemptAuthorizer(authorizer: nil)
            let result = try await attempt.perform { authorizer in
                try await MCPToolSourceOperation.inspect(
                    descriptor,
                    authorizer: authorizer
                )
            }
            return inspection(from: result)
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
