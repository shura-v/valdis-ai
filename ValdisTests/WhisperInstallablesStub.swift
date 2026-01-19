import Foundation
@testable import Valdis

enum WhisperInstallablesStub {
    static func stub() -> StorageInstallablesClient {
        StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in true },
            localURL: { _, _, modelID in
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("valdis-tests", isDirectory: true)
                    .appendingPathComponent("whisper", isDirectory: true)
                    .appendingPathComponent(modelID, isDirectory: true)
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                return root
            },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}
