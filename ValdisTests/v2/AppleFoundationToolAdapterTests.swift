import Foundation
import FoundationModels
import XCTest
@testable import Valdis

@available(iOS 26, macOS 26, *)
final class AppleFoundationToolAdapterTests: XCTestCase {
    func testRecoverableToolFailureReturnsStructuredErrorPayload() async throws {
        let factory = AppleFoundationToolAdapterFactory(
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .failure(
                        AppError(
                            code: .location(.permissionDenied),
                            context: nil,
                            details: AppErrorDetails([
                                "tool_call_id": request.toolCallID.uuidString,
                                "tool_name": request.toolName,
                                "reason": "location_permission_denied"
                            ]),
                            underlying: nil
                        )
                    )
                }
            ),
            uuidProvider: { UUID(uuidString: "00000000-0000-0000-0000-000000000321")! }
        )

        let tool = try factory.executorBackedTool(
            from: ToolDefinitionCatalog.nearbyPlaces.definition(enabled: true)
        )

        let output = try await tool.call(
            arguments: GeneratedContent(json: "{\"query\":\"coffee\"}")
        )

        XCTAssertEqual(
            try JSONValue(data: Data(output.utf8)),
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.location(.permissionDenied).stableCode),
                    "message": .string("Location access is denied. Allow location access and try again.")
                ])
            ])
        )
    }

    func testRecoverableToolTimeoutReturnsStructuredErrorPayload() async throws {
        let definition = ToolDefinitionDTO(
            id: ToolDefinitionCatalog.nearbyPlaces.id,
            name: ToolDefinitionCatalog.nearbyPlaces.name,
            display_name: ToolDefinitionCatalog.nearbyPlaces.displayName,
            description: ToolDefinitionCatalog.nearbyPlaces.description,
            input_schema: ToolDefinitionCatalog.nearbyPlaces.inputSchema,
            enabled: true,
            execution_policy: ToolExecutionPolicyDTO(
                timeout_seconds: 0.01
            ),
            system_instruction: ToolDefinitionCatalog.nearbyPlaces.systemInstruction
        )
        let factory = AppleFoundationToolAdapterFactory(
            toolExecutor: ToolExecutorClient(
                execute: { _ in
                    try? await Task.sleep(for: .seconds(1))
                    return .success(
                        ToolExecutionResult(
                            toolCallID: UUID(),
                            toolName: NearbyPlacesTool.name,
                            output: .object([:])
                        )
                    )
                }
            )
        )

        let tool = try factory.executorBackedTool(from: definition)

        let output = try await tool.call(
            arguments: GeneratedContent(json: "{\"query\":\"coffee\"}")
        )

        XCTAssertEqual(
            try JSONValue(data: Data(output.utf8)),
            .object([
                "status": .string("error"),
                "error": .object([
                    "code": .string(AppErrorCode.inference(.toolExecutionTimedOut).stableCode),
                    "message": .string("Tool execution timed out. Try again.")
                ])
            ])
        )
    }

    func testRecoverableToolInvalidInputStillThrows() async throws {
        let factory = AppleFoundationToolAdapterFactory(
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .failure(
                        AppError(
                            code: .inference(.toolExecutionInvalidInput),
                            context: nil,
                            details: AppErrorDetails([
                                "tool_call_id": request.toolCallID.uuidString,
                                "tool_name": request.toolName,
                                "reason": "Missing required argument 'query'."
                            ]),
                            underlying: nil
                        )
                    )
                }
            )
        )

        let tool = try factory.executorBackedTool(
            from: ToolDefinitionCatalog.nearbyPlaces.definition(enabled: true)
        )

        do {
            _ = try await tool.call(
                arguments: GeneratedContent(json: "{\"query\":\"coffee\"}")
            )
            XCTFail("Expected invalid input failure to stay fatal")
        } catch {
            XCTAssertTrue(true)
        }
    }
}
