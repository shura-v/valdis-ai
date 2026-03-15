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
                    return try await Self.stubLive.execute(request)
                }

                return try await tool.execute(
                    request: request,
                    context: context
                )
            }
        )
    }
}
