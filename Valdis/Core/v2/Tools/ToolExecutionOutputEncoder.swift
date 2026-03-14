import Foundation
import FoundationModels

enum ToolExecutionOutputEncoder {
    static func string(from output: JSONValue) throws -> String {
        if case let .string(string) = output {
            return string
        }
        return try canonicalJSONString(from: output)
    }

    @available(iOS 26, macOS 26, *)
    static func generatedContent(from output: JSONValue) throws -> GeneratedContent {
        let json = try canonicalJSONString(from: output)
        return try GeneratedContent(json: json)
    }

    static func canonicalize(jsonString: String) -> String {
        guard let data = jsonString.data(using: .utf8) else {
            return jsonString
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let canonicalData = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let canonicalString = String(data: canonicalData, encoding: .utf8) else {
            return jsonString
        }
        return canonicalString
    }

    private static func canonicalJSONString(from output: JSONValue) throws -> String {
        let data = try output.encodedData()
        guard let string = String(data: data, encoding: .utf8) else {
            throw ProviderError.operationFailed("Failed to encode tool execution output")
        }
        return canonicalize(jsonString: string)
    }
}
