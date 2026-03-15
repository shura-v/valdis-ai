import Foundation

struct OllamaChatResponse: Decodable, Sendable {
    struct Message: Sendable {
        struct ToolCall: Decodable, Equatable, Sendable {
            struct Function: Decodable, Equatable, Sendable {
                let name: String
                let arguments: JSONValue
            }

            let function: Function
        }

        let content: String
        let images: [String]
        let toolCalls: [ToolCall]
    }

    let message: Message
    let evalCount: Int?

    private enum CodingKeys: String, CodingKey {
        case message
        case evalCount = "eval_count"
    }
}

extension OllamaChatResponse.Message: Decodable {
    private enum CodingKeys: String, CodingKey {
        case content
        case images
        case toolCalls = "tool_calls"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.images = try container.decodeIfPresent([String].self, forKey: .images) ?? []
        self.toolCalls = try container.decodeIfPresent([ToolCall].self, forKey: .toolCalls) ?? []
    }
}
