import Foundation

extension ToolExecutorClient {
    static func live(
        now: @escaping @Sendable () -> Date = Date.init,
        timeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) -> Self {
        let context = ToolExecutionContext(
            now: now,
            timeZone: timeZone
        )
        return Self(
            execute: { request in
                guard let tool = ClientToolRegistry.tool(named: request.toolName) else {
                    return .failure(
                        AppError(
                            code: .inference(.toolExecutionUnknown),
                            context: nil,
                            details: AppErrorDetails([
                                "tool_call_id": request.toolCallID.uuidString,
                                "tool_name": request.toolName,
                                "available_tool_names": ClientToolRegistry.allNames
                                    .sorted()
                                    .joined(separator: ",")
                            ]),
                            underlying: nil
                        )
                    )
                }

                return try await tool.execute(
                    request: request,
                    context: context
                )
            }
        )
    }
}
