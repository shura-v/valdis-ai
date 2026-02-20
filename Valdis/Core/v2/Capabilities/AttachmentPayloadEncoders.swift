import Foundation

struct AttachmentPayloadEncoderDescriptor: Equatable, Sendable {
    var kind: AttachmentKind

    init(kind: AttachmentKind) {
        self.kind = kind
    }
}

struct AttachmentPayloadEncoders: Equatable, Sendable {
    var ordered: [AttachmentPayloadEncoderDescriptor]

    init(ordered: [AttachmentPayloadEncoderDescriptor]) {
        self.ordered = ordered
    }
}

extension AttachmentPayloadEncoders {
    static let noop = Self(ordered: [])

    static let localLlmDefaults = Self(
        ordered: [
            AttachmentPayloadEncoderDescriptor(kind: .image)
        ]
    )
}
