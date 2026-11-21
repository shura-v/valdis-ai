import SwiftData

// Promote temporary rows while both they and the complete V5 destination records are still accessible.
enum HistoryPromotionSchema: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 1, 0)
    static let models = AppSchemaV5.models + [AppSchemaV3.TempConversation.self, AppSchemaV3.TempMessage.self]
}
