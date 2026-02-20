import Foundation

enum LlmAttachmentSupportState: String, Equatable, Sendable {
    case unknown
    case supported
    case unsupported
}

struct LlmModelSupportSnapshot: Equatable, Sendable {
    var image: LlmAttachmentSupportState

    init(image: LlmAttachmentSupportState) {
        self.image = image
    }
}

extension LlmModelSupportSnapshot {
    static let unknown = Self(image: .unknown)
}

func makeUnknownModelSupportCache(models: [LlmModel]) -> [String: LlmModelSupportSnapshot] {
    var cache: [String: LlmModelSupportSnapshot] = [:]
    cache.reserveCapacity(models.count)
    for model in models {
        cache[model.id] = .unknown
    }
    return cache
}
