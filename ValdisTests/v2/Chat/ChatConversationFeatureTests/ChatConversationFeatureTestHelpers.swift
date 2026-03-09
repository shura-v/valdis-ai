import ComposableArchitecture
import XCTest

@testable import Valdis

// MARK: - Test Helpers

actor ResumeRecorder {
    private var requests: [ServerBackedResponseResumeRequest] = []

    func record(_ request: ServerBackedResponseResumeRequest) {
        requests.append(request)
    }

    func all() -> [ServerBackedResponseResumeRequest] {
        requests
    }
}
