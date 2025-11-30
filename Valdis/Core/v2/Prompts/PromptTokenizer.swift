import Foundation
import TikTokenSwift

actor PromptTokenizer {
    private nonisolated(unsafe) let model: GptModel
    private var encoding: Encoding?

    init(model: GptModel = .gpt4o) {
        self.model = model
    }

    func countTokens(in value: String) async -> Int? {
        do {
            if encoding == nil {
                encoding = try await TikTokenSwift.shared.getEncoding(model: model)
            }
            guard let encoding else { return nil }
            let tokens = try encoding.encode(value: value, treatSpecialAsNormal: true)
            return tokens.count
        } catch {
            return nil
        }
    }
}
