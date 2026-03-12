import Foundation

enum ToolExecutionOutputEncoder {
    static func string(from output: JSONValue) throws -> String {
        if case let .string(string) = output {
            return string
        }
        let data = try output.encodedData()
        guard let string = String(data: data, encoding: .utf8) else {
            throw ProviderError.operationFailed("Failed to encode tool execution output")
        }
        return string
    }
}
