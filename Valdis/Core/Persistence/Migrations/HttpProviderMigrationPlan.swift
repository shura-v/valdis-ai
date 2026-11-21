import Foundation
import SwiftData

enum HttpProviderMigration {
    private static let legacyHTTPKinds: Set<String> = ["ollama", "openAICompatible", "anthropic"]

    static var stage: MigrationStage {
        .custom(fromVersion: AppSchemaV5.self, toVersion: AppSchemaV6.self,
                willMigrate: removeLegacyHTTPProviders, didMigrate: nil)
    }

    private static func removeLegacyHTTPProviders(_ context: ModelContext) throws {
        var discarded: [AppSchemaV5.ProviderInstance] = []
        for row in try context.fetch(FetchDescriptor<AppSchemaV5.ProviderInstance>()) {
            func invalid(_ field: String) -> AppError {
                AppError(code: .provider(.misconfigured), details: AppErrorDetails([
                    "migration": "V5→V6", "instance_id": row.id.uuidString, "invalid_field": field,
                ]))
            }
            if legacyHTTPKinds.contains(row.providerKindRaw) {
                guard row.capabilityRaw == "llm" else { throw invalid("capability") }
                discarded.append(row)
                continue
            }
            guard ["apple", "whisper", "ttsKit", "serverBacked"].contains(row.providerKindRaw) else {
                throw invalid("providerKind")
            }
            guard let data = row.paramsData else { continue }
            guard var params = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw invalid("paramsData")
            }
            // V6 drops paramsData; only the retired integer limit is safe to discard on a retained provider.
            if params.removeValue(forKey: "realtimePayloadLimitBytes") != nil {
                struct LegacyLimit: Decodable { let realtimePayloadLimitBytes: Int }
                guard (try? JSONDecoder().decode(LegacyLimit.self, from: data)) != nil else {
                    throw invalid("realtimePayloadLimitBytes")
                }
            }
            guard params.isEmpty else { throw invalid("paramsData") }
        }

        let discardedIDs = Set(discarded.map(\.id))
        for selection in try context.fetch(FetchDescriptor<RoleSelection>()) where discardedIDs.contains(selection.instanceId) {
            context.delete(selection)
        }
        for resource in try context.fetch(FetchDescriptor<LastResource>()) where discardedIDs.contains(resource.instanceId) {
            context.delete(resource)
        }
        for hint in try context.fetch(FetchDescriptor<AppSchemaV5.LastInstance>()) {
            if discardedIDs.contains(hint.lastInstanceId) || (hint.capabilityRaw == "llm" && legacyHTTPKinds.contains(hint.providerKindRaw)) {
                context.delete(hint)
            }
        }
        for row in discarded { context.delete(row) }
        if context.hasChanges { try context.save() }
    }
}
