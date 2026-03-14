import Foundation
import FoundationModels

@available(iOS 26, macOS 26, *)
struct AppleFoundationToolAdapterFactory: Sendable {
    struct ExecutorBackedTool: Tool {
        let definition: ToolDefinitionDTO
        let executor: ToolExecutorClient
        let uuidProvider: @Sendable () -> UUID
        let parameters: GenerationSchema

        var name: String { definition.name }
        var description: String { definition.description }

        func call(arguments: GeneratedContent) async throws -> String {
            let payload = try JSONValue(data: Data(arguments.jsonString.utf8))
            let request = ToolExecutionRequest(
                toolCallID: uuidProvider(),
                toolName: definition.name,
                arguments: payload,
                executionPolicy: definition.execution_policy
            )

            let outcome = try await ToolExecutionRuntimeSupport.executeWithTimeout(
                request: request
            ) {
                try await executor.execute(request)
            }

            let normalizedOutcome = if let tool = ClientToolRegistry.tool(named: request.toolName) {
                tool.normalize(
                    outcome: outcome,
                    request: request
                )
            } else {
                outcome
            }

            switch normalizedOutcome {
            case let .success(result):
                return try ToolExecutionOutputEncoder.string(from: result.output)
            case let .recoverable(result, _):
                return try ToolExecutionOutputEncoder.string(from: result.output)
            case let .failure(appError):
                throw appError
            }
        }
    }

    private let toolExecutor: ToolExecutorClient
    private let uuidProvider: @Sendable () -> UUID
    init(
        toolExecutor: ToolExecutorClient,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.toolExecutor = toolExecutor
        self.uuidProvider = uuidProvider
    }

    func makeTools(from definitions: [ToolDefinitionDTO]) throws -> [any Tool] {
        try definitions
            .filter(\.enabled)
            .map(executorBackedTool(from:))
    }

    func executorBackedTool(from definition: ToolDefinitionDTO) throws -> ExecutorBackedTool {
        let schema = try GenerationSchema(
            root: AppleTranscriptUtils().dynamicSchema(
                from: definition.input_schema,
                name: definition.name,
                fallbackDescription: definition.description
            ),
            dependencies: []
        )
        return ExecutorBackedTool(
            definition: definition,
            executor: toolExecutor,
            uuidProvider: uuidProvider,
            parameters: schema
        )
    }
}
