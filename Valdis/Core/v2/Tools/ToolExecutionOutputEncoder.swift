import Foundation
import FoundationModels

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

    @available(iOS 26, macOS 26, *)
    static func generatedContent(from output: JSONValue) throws -> GeneratedContent {
        let data = try output.encodedData()
        guard let json = String(data: data, encoding: .utf8) else {
            throw ProviderError.operationFailed("Failed to encode tool execution output")
        }
        return try GeneratedContent(json: json)
    }
}
