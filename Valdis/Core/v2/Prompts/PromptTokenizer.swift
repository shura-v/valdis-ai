import Dependencies
import Foundation
import TikTokenSwift
import XCTestDynamicOverlay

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

struct TokenCounterClient: Sendable {
    var count: @Sendable (_ value: String) async -> Int?
}

extension TokenCounterClient {
    static let unimplemented = Self(
        count: { _ in
#if DEBUG
            XCTFail("TokenCounterClient.count is unimplemented")
#endif
            return nil
        }
    )

    static let testValue = Self(count: { _ in 0 })

    static func live(tokenizer: PromptTokenizer) -> Self {
        Self(
            count: { value in
                await tokenizer.countTokens(in: value)
            }
        )
    }
}

private enum TokenCounterClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = TokenCounterClient.live(tokenizer: PromptTokenizer())
    static let testValue = TokenCounterClient.testValue
}

extension DependencyValues {
    var tokenCounter: TokenCounterClient {
        get { self[TokenCounterClientKey.self] }
        set { self[TokenCounterClientKey.self] = newValue }
    }
}
