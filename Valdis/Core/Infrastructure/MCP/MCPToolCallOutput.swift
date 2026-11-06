import Foundation
import MCP

enum MCPToolCallOutput {
    /// Text the model receives: text items as they are, other items as `[type mimeType]` lines
    /// without their binary data.
    static func text(from content: [Tool.Content]) -> String {
        content
            .map { item in
                switch item {
                case let .text(text, _, _):
                    text
                case let .image(_, mimeType, _, _):
                    placeholder("image", mimeType: mimeType)
                case let .audio(_, mimeType, _, _):
                    placeholder("audio", mimeType: mimeType)
                case let .resource(resource, _, _):
                    placeholder("resource", mimeType: resource.mimeType)
                case let .resourceLink(_, _, _, _, mimeType, _):
                    placeholder("resource_link", mimeType: mimeType)
                }
            }
            .joined(separator: "\n")
    }

    private static func placeholder(_ type: String, mimeType: String?) -> String {
        guard let mimeType, mimeType.isEmpty == false else { return "[\(type)]" }
        return "[\(type) \(mimeType)]"
    }
}

extension Value {
    /// Integral numbers become `.int`, so servers that declare integer parameters accept them.
    init(jsonValue value: JSONValue) {
        switch value {
        case .null:
            self = .null
        case let .bool(bool):
            self = .bool(bool)
        case let .number(number):
            if number.rounded() == number, abs(number) <= 9_007_199_254_740_992 {
                self = .int(Int(number))
            } else {
                self = .double(number)
            }
        case let .string(string):
            self = .string(string)
        case let .array(values):
            self = .array(values.map(Value.init(jsonValue:)))
        case let .object(values):
            self = .object(values.mapValues(Value.init(jsonValue:)))
        }
    }
}
