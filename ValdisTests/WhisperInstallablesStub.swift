import Foundation
@testable import Valdis

enum WhisperInstallablesStub {
    static func stub() -> StorageInstallablesClient {
        StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in true },
            localURL: { _, _, _ in URL(fileURLWithPath: "/tmp") },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}
