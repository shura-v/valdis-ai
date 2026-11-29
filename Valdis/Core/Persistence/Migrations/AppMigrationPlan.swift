import CoreData
import SwiftData

// Both V1/V2 shapes existed with the same version IDs. Select by entity hashes before opening the store.
func migrationPlan(forStoreAt url: URL) throws -> any SchemaMigrationPlan.Type {
    guard FileManager.default.fileExists(atPath: url.path) else { return AppMigrationPlan.self }
    let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
        ofType: NSSQLiteStoreType, at: url, options: [NSReadOnlyPersistentStoreOption: true]
    )
    // V4 and later have no temporary messages; ordinary opens need no model reconstruction.
    guard let hashes = metadata[NSStoreModelVersionHashesKey] as? [String: Data],
          hashes["TempMessage"] != nil else { return AppMigrationPlan.self }

    func matches(_ schema: any VersionedSchema.Type) throws -> Bool {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: schema.models) else {
            throw AppError(code: .storage(.historyLoadFailed), details: AppErrorDetails(["schema": String(describing: schema)]))
        }
        return model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
    }
    if try matches(AppSchemaV1.self) || matches(AppSchemaV2.self) { return ExpandedHistoryMigrationPlan.self }
    return EarlyReleaseMigrationPlan.self
}

private enum EarlyReleaseMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [ReleasedSchemaV1.self, ReleasedSchemaV2.self, AppSchemaV3.self, HistoryPromotionSchema.self, AppSchemaV5.self, AppSchemaV6.self]
    }

    static var stages: [MigrationStage] { [
        .lightweight(fromVersion: ReleasedSchemaV1.self, toVersion: ReleasedSchemaV2.self),
        .lightweight(fromVersion: ReleasedSchemaV2.self, toVersion: AppSchemaV3.self),
        .lightweight(fromVersion: AppSchemaV3.self, toVersion: HistoryPromotionSchema.self),
        promoteHistoryToV5,
        HttpProviderMigration.stage,
    ] }
}

private enum ExpandedHistoryMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [AppSchemaV1.self, AppSchemaV2.self, HistoryPromotionSchema.self, AppSchemaV5.self, AppSchemaV6.self]
    }
    static var stages: [MigrationStage] { [
        .lightweight(fromVersion: AppSchemaV1.self, toVersion: AppSchemaV2.self),
        .lightweight(fromVersion: AppSchemaV2.self, toVersion: HistoryPromotionSchema.self),
        promoteHistoryToV5,
        HttpProviderMigration.stage,
    ] }
}

private var promoteHistoryToV5: MigrationStage {
    .custom(fromVersion: HistoryPromotionSchema.self, toVersion: AppSchemaV5.self,
            willMigrate: promoteTempHistory, didMigrate: backfillConversationErrorCodes)
}

enum AppMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [AppSchemaV4.self, AppSchemaV5.self, AppSchemaV6.self] }
    static var stages: [MigrationStage] { [
        .custom(fromVersion: AppSchemaV4.self, toVersion: AppSchemaV5.self,
                willMigrate: nil, didMigrate: backfillConversationErrorCodes),
        HttpProviderMigration.stage,
    ] }
}
