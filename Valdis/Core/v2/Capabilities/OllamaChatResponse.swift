import Foundation

struct OllamaChatResponse: Decodable, Sendable {
    struct Message: Sendable {
        let content: String
        let images: [String]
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
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.images = try container.decodeIfPresent([String].self, forKey: .images) ?? []
    }
}
