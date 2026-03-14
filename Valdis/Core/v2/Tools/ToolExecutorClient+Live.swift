import Foundation

extension ToolExecutorClient {
    static func live(
        now: @escaping @Sendable () -> Date = Date.init,
        timeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) -> Self {
        Self(
            execute: { request in
                switch request.toolName {
                case CurrentDateTimeTool.name:
                    return await CurrentDateTimeTool.execute(
                        request: request,
                        now: now,
                        timeZone: timeZone()
                    )
                case NearbyPlacesTool.name:
                    return try await NearbyPlacesTool.execute(request: request)
                default:
                    return try await Self.stubLive.execute(request)
                }
            }
        )
    }
}
