import Foundation

enum LlmModalitySupportState: String, Equatable, Sendable {
    case unknown
    case supported
    case unsupported
}

struct LlmModelSupportSnapshot: Equatable, Sendable {
    var text: LlmModalitySupportState
    var image: LlmModalitySupportState
    var tools: LlmModalitySupportState

    init(
        text: LlmModalitySupportState = .supported,
        image: LlmModalitySupportState = .unknown,
        tools: LlmModalitySupportState = .unknown
    ) {
        self.text = text
        self.image = image
        self.tools = tools
    }
}

extension LlmModelSupportSnapshot {
    static let unknown = Self(text: .supported, image: .unknown, tools: .unknown)
}

func makeUnknownModelSupportCache(models: [LlmModel]) -> [String: LlmModelSupportSnapshot] {
    var cache: [String: LlmModelSupportSnapshot] = [:]
    cache.reserveCapacity(models.count)
    for model in models {
        cache[model.id] = LlmModelSupportSnapshot(
            text: model.supportedInputs.text,
            image: model.supportedInputs.image,
            tools: model.supportedInputs.tools
        )
    }
    return cache
}
