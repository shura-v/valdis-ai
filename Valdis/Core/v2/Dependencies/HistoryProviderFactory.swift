import Dependencies
import Foundation
import XCTestDynamicOverlay

struct HistoryProviderFactory: Sendable {
    var make: @Sendable (_ conversationID: UUID, _ descriptor: ProviderDescriptor) async throws -> any HistoryProvider
}

extension HistoryProviderFactory {
    static var unimplemented: Self {
        Self { _, _ in
            XCTFail("HistoryProviderFactory.make is unimplemented")
            throw HistoryProviderFactoryError.unimplemented
        }
    }
}

enum HistoryProviderFactoryError: Error, Sendable {
    case unimplemented
}

private enum HistoryProviderFactoryKey: DependencyKey {
    static let liveValue: HistoryProviderFactory = .unimplemented
    static let testValue: HistoryProviderFactory = .unimplemented
    static let previewValue: HistoryProviderFactory = .unimplemented
}

extension DependencyValues {
    var historyProviderFactory: HistoryProviderFactory {
        get { self[HistoryProviderFactoryKey.self] }
        set { self[HistoryProviderFactoryKey.self] = newValue }
    }
}
