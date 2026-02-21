import Foundation

enum LlmModalitySupportState: String, Equatable, Sendable {
    case unknown
    case supported
    case unsupported
}

struct LlmModelSupportSnapshot: Equatable, Sendable {
    var text: LlmModalitySupportState
    var image: LlmModalitySupportState

    init(
        text: LlmModalitySupportState = .supported,
        image: LlmModalitySupportState = .unknown
    ) {
        self.text = text
        self.image = image
    }
}

extension LlmModelSupportSnapshot {
    static let unknown = Self(text: .supported, image: .unknown)
}

func makeUnknownModelSupportCache(models: [LlmModel]) -> [String: LlmModelSupportSnapshot] {
    var cache: [String: LlmModelSupportSnapshot] = [:]
    cache.reserveCapacity(models.count)
    for model in models {
        cache[model.id] = LlmModelSupportSnapshot(
            text: model.supportedInputs.text,
            image: model.supportedInputs.image
        )
    }
    return cache
}
