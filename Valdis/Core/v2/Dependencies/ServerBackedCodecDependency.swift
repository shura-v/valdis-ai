import Dependencies
import Foundation

private enum ServerBackedCodecKey: DependencyKey {
    static let liveValue = ServerBackedCodec()
    static let testValue = ServerBackedCodec()
    static let previewValue = ServerBackedCodec()
}

public extension DependencyValues {
    var serverBackedCodec: ServerBackedCodec {
        get { self[ServerBackedCodecKey.self] }
        set { self[ServerBackedCodecKey.self] = newValue }
    }
}
