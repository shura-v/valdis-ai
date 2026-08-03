struct MCPServerRowMock: Equatable, Identifiable, Sendable {
    let name: String
    let status: MCPServerRowStatus
    let isEnabled: Bool

    var id: String { name }
}

enum MCPServerRowMocks {
    static let setup: [MCPServerRowMock] = [
        MCPServerRowMock(
            name: "Filesystem",
            status: .ready,
            isEnabled: true
        ),
        MCPServerRowMock(
            name: "GitHub",
            status: .failed(AppError(code: .mcp(.invalidURLValue))),
            isEnabled: true
        ),
        MCPServerRowMock(
            name: "Web Search",
            status: .loading,
            isEnabled: true
        )
    ]
}
