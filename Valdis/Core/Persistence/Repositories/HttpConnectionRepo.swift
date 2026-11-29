import Foundation
import SwiftData

/// HTTP Setup storage. Share one actor per V6 container. Call `list()` after a successful
/// `save(_:)` or `delete(_:)` for a fresh snapshot. Neither mutation selects a provider or model.
actor HttpConnectionRepo {
    struct Connection: Identifiable, Equatable, Sendable {
        let id: UUID
        let alias: String
        let apiType: LlmAPIType
        let baseURL: String
        /// A credential is referenced (and can be removed), not proof that Keychain is accessible.
        let hasAPIKey: Bool
    }

    struct SaveRequest: Equatable, Sendable {
        /// nil creates; a non-nil ID must identify an existing HTTP LLM connection.
        let id: UUID?
        let alias: String
        let apiType: LlmAPIType
        let baseURL: String
        let credential: CredentialChange

        enum CredentialChange: Equatable, Sendable {
            case unchanged, replace(String), remove
        }
    }

    private typealias Row = AppSchemaV6.ProviderInstance
    private let container: ModelContainer
    private let secrets: SecretClient
    private let selectionWriteLock: NSLock

    private let didCommit: @Sendable (UUID, Set<Capability>) async -> Void

    init(container: ModelContainer, secrets: SecretClient = .live, selectionWriteLock: NSLock = NSLock(),
         didCommit: @escaping @Sendable (UUID, Set<Capability>) async -> Void = { _, _ in }) {
        self.container = container
        self.secrets = secrets
        self.selectionWriteLock = selectionWriteLock
        self.didCommit = didCommit
    }

    func list() throws -> [Connection] {
        try withContext { context in
            let descriptor = FetchDescriptor<Row>(predicate: #Predicate { $0.capabilityRaw == "llm" && $0.providerKindRaw == "http" },
                                                  sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.id)])
            return try context.fetch(descriptor).map { row in
                guard let apiType = LlmAPIType(rawValue: row.apiTypeRaw) else {
                    throw AppError(code: .provider(.misconfigured), details: AppErrorDetails(["invalid_field": "apiType"]))
                }
                return Connection(id: row.id, alias: row.label, apiType: apiType, baseURL: row.baseURL, hasAPIKey: !row.keychainRef.isEmpty)
            }
        }
    }

    func save(_ request: SaveRequest) async throws {
        guard let url = URLComponents(string: request.baseURL, encodingInvalidCharacters: false),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw AppError(code: .provider(.invalidBaseURL))
        }
        _ = try HttpLlmCapability.Configuration(apiType: request.apiType, baseURL: request.baseURL)
        let id = try withContext { context in
            let row: Row
            if let id = request.id {
                row = try connection(id, in: context)
            } else {
                row = Row()
                row.id = UUID()
                context.insert(row)
            }
            let edits = try credentialEdits(request.credential, for: row, in: context)
            row.label = request.alias
            row.apiTypeRaw = request.apiType.rawValue
            row.baseURL = request.baseURL
            row.updatedAt = .now
            try commit(context, edits)
            return row.id
        }
        await didCommit(id, [])
    }

    func delete(_ id: UUID) async throws {
        let removedSelections = try selectionWriteLock.withLock { try deleteAndClearReferences(id) }
        await didCommit(id, removedSelections)
    }

    private func deleteAndClearReferences(_ id: UUID) throws -> Set<Capability> {
        try withContext { context in
            let row = try connection(id, in: context)
            let edits = try credentialEdits(.remove, for: row, in: context)
            // Individual deletions are staged; a batch delete might commit ahead of the credential.
            let selections = try context.fetch(FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.instanceId == id }))
            let capabilities = Set(selections.map(\.capability))
            for selection in selections { context.delete(selection) }
            for resource in try context.fetch(FetchDescriptor<LastResource>(predicate: #Predicate { $0.instanceId == id })) {
                context.delete(resource)
            }
            for hint in try context.fetch(FetchDescriptor<LastInstance>(predicate: #Predicate { $0.lastInstanceId == id })) {
                context.delete(hint)
            }
            context.delete(row)
            try commit(context, edits)
            return capabilities
        }
    }

    private func withContext<T>(_ operation: (ModelContext) throws -> T) throws -> T {
        guard container.schema.version == AppSchemaV6.versionIdentifier else {
            throw AppError(code: .provider(.misconfigured), details: AppErrorDetails(["required_schema": "V6"]))
        }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do { return try operation(context) }
        catch let error as AppError { throw error }
        catch { throw AppError(code: .provider(.operationFailed), underlying: AppError.from(error).underlying) }
    }

    private func connection(_ id: UUID, in context: ModelContext) throws -> Row {
        let rows = try context.fetch(FetchDescriptor<Row>(predicate: #Predicate { $0.id == id }))
        guard rows.count == 1, let row = rows.first, row.capabilityRaw == "llm", row.providerKindRaw == "http" else {
            throw AppError(code: .provider(.unavailable), details: AppErrorDetails(["instance_id": id.uuidString]))
        }
        return row
    }

    private func credentialEdits(_ change: SaveRequest.CredentialChange, for row: Row, in context: ModelContext) throws -> [SecretClient.Edit] {
        guard change != .unchanged else { return [] }
        let id = row.id
        let ref = row.keychainRef
        let otherOwners = FetchDescriptor<Row>(predicate: #Predicate { $0.id != id && $0.keychainRef == ref })
        let owned = try !ref.isEmpty && context.fetchCount(otherOwners) == 0
        let previous = owned ? try secrets.read(ref) : nil
        let removePrevious: [SecretClient.Edit] = previous.map { [.remove(ref, $0)] } ?? []
        if case let .replace(key) = change {
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(code: .provider(.apiKeyMissing)) }
            let item = SecretClient.Item(value: key, synchronizable: previous?.synchronizable ?? false)
            row.authKindRaw = AuthKind.bearer.rawValue
            if previous == item { return [] }
            // Fresh ref: even a session retaining an earlier endpoint cannot read the replacement key.
            let newRef = "kc.http.\(UUID().uuidString)"
            row.keychainRef = newRef
            return [.add(newRef, item)] + removePrevious
        }
        row.keychainRef = ""
        row.authKindRaw = AuthKind.none.rawValue
        return removePrevious
    }

    private func commit(_ context: ModelContext, _ edits: [SecretClient.Edit]) throws {
        var applied = 0
        do {
            for edit in edits {
                try secrets.write(edit)
                applied += 1
            }
            try context.save()
        } catch let failure {
            var rollbackErrors: [String] = []
            for edit in edits.prefix(applied).reversed() {
                do { try secrets.write(edit.inverse) }
                catch {
                    let cause = AppError.from(error)
                    rollbackErrors.append(cause.debugDetails ?? cause.summary)
                }
            }
            guard rollbackErrors.isEmpty else {
                let cause = AppError.from(failure)
                throw AppError(code: .provider(.operationFailed), details: AppErrorDetails([
                    "initial_failure": cause.debugDetails ?? cause.summary,
                    "credential_rollback": rollbackErrors.joined(separator: "; "),
                ]))
            }
            throw failure
        }
    }
}
