import ComposableArchitecture
import Foundation

@DependencyClient
struct HttpConnectionStorageClient: Sendable {
    var list: @Sendable () async throws -> [HttpConnectionRepo.Connection]
    var save: @Sendable (HttpConnectionRepo.SaveRequest) async throws -> Void
    var delete: @Sendable (UUID) async throws -> Void

    static let noop = Self(
        list: { [] },
        save: { _ in },
        delete: { _ in }
    )

    static func spy(
        initialConnections: [HttpConnectionRepo.Connection] = [],
        saveError: (any Error)? = nil,
        deleteError: (any Error)? = nil
    ) -> (client: Self, spy: Spy) {
        let spy = Spy(
            connections: initialConnections,
            saveError: saveError,
            deleteError: deleteError
        )
        let client = Self(
            list: { try await spy.list() },
            save: { try await spy.save($0) },
            delete: { try await spy.delete($0) }
        )
        return (client, spy)
    }

    actor Spy {
        private var connections: [HttpConnectionRepo.Connection]
        private let saveError: (any Error)?
        private let deleteError: (any Error)?
        private(set) var listCallCount = 0
        private(set) var savedRequests: [HttpConnectionRepo.SaveRequest] = []
        private(set) var deletedIDs: [UUID] = []

        init(
            connections: [HttpConnectionRepo.Connection] = [],
            saveError: (any Error)? = nil,
            deleteError: (any Error)? = nil
        ) {
            self.connections = connections
            self.saveError = saveError
            self.deleteError = deleteError
        }

        func list() throws -> [HttpConnectionRepo.Connection] {
            listCallCount += 1
            return connections
        }

        func save(_ request: HttpConnectionRepo.SaveRequest) throws {
            if let saveError {
                throw saveError
            }
            savedRequests.append(request)
        }

        func delete(_ id: UUID) throws {
            if let deleteError {
                throw deleteError
            }
            deletedIDs.append(id)
        }
    }

    static func live(repository: HttpConnectionRepo) -> Self {
        Self(
            list: { try await repository.list() },
            save: { try await repository.save($0) },
            delete: { try await repository.delete($0) }
        )
    }
}
