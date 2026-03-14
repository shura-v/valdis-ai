import Dependencies
import Foundation
import XCTestDynamicOverlay

struct ToolExecutionRequest: Equatable, Sendable {
    let toolCallID: UUID
    let toolName: String
    let arguments: JSONValue
    let executionPolicy: ToolExecutionPolicyDTO

    init(
        toolCallID: UUID,
        toolName: String,
        arguments: JSONValue,
        executionPolicy: ToolExecutionPolicyDTO = .init()
    ) {
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.arguments = arguments
        self.executionPolicy = executionPolicy
    }
}

struct ToolExecutionResult: Equatable, Sendable {
    let toolCallID: UUID
    let toolName: String
    let output: JSONValue

    init(
        toolCallID: UUID,
        toolName: String,
        output: JSONValue
    ) {
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.output = output
    }
}

enum ToolExecutionOutcome: Equatable, Sendable {
    case success(ToolExecutionResult)
    case recoverable(result: ToolExecutionResult, appError: AppError)
    case failure(AppError)
}

struct ToolExecutorClient: Sendable {
    var execute: @Sendable (_ request: ToolExecutionRequest) async throws -> ToolExecutionOutcome
}

extension ToolExecutorClient {
    static let stubLive = Self(
        execute: { request in
            .failure(
                AppError(
                    code: .inference(.toolExecutionUnavailable),
                    context: nil,
                    details: AppErrorDetails([
                        "tool_call_id": request.toolCallID.uuidString,
                        "tool_name": request.toolName,
                        "executor": "stub_live"
                    ]),
                    underlying: nil
                )
            )
        }
    )

    static let noop = Self(
        execute: { request in
            .failure(
                AppError(
                    code: .inference(.toolExecutionUnavailable),
                    context: nil,
                    details: AppErrorDetails([
                        "tool_call_id": request.toolCallID.uuidString,
                        "tool_name": request.toolName
                    ]),
                    underlying: nil
                )
            )
        }
    )

    static let unimplemented = Self(
        execute: { request in
            XCTFail("ToolExecutorClient.execute(\(request.toolName)) is unimplemented")
            return .failure(
                AppError(
                    code: .inference(.toolExecutionUnavailable),
                    context: nil,
                    details: AppErrorDetails([
                        "tool_call_id": request.toolCallID.uuidString,
                        "tool_name": request.toolName
                    ]),
                    underlying: nil
                )
            )
        }
    )
}

private enum ToolExecutorClientKey: DependencyKey {
    static let liveValue = ToolExecutorClient.live()
    static let testValue = ToolExecutorClient.unimplemented
    static let previewValue = ToolExecutorClient.live()
}

extension DependencyValues {
    var toolExecutor: ToolExecutorClient {
        get { self[ToolExecutorClientKey.self] }
        set { self[ToolExecutorClientKey.self] = newValue }
    }
}
