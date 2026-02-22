import Dependencies
import Logging
import XCTest
@testable import Valdis

final class HistoryClientStateTests: XCTestCase {
    var storage: Storage!
    var historyStateRepo: HistoryStateRepo!
    var historySyncStateClient: HistorySyncStateClient!
    let logger = Logger(label: "HistoryClientStateTests")

    override func setUpWithError() throws {
        try super.setUpWithError()
        storage = try Storage.makeInMemoryTestStorage()
        historyStateRepo = storage.historyState
        historySyncStateClient = HistorySyncStateClient(historyStateRepo: historyStateRepo, logger: logger)
    }

    override func tearDownWithError() throws {
        historySyncStateClient = nil
        historyStateRepo = nil
        storage = nil
        try super.tearDownWithError()
    }
}
