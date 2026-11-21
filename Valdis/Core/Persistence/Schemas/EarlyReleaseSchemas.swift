import SwiftData

// The first writers predate lastAppErrorCodeRaw. Later plans reused the live Conversation for V1/V2.
enum ReleasedSchemaV1: VersionedSchema {
    static let versionIdentifier = AppSchemaV1.versionIdentifier
    static let models = AppSchemaV1.models.map { $0 == Conversation.self ? AppSchemaV4.Conversation.self : $0 }
}

enum ReleasedSchemaV2: VersionedSchema {
    static let versionIdentifier = AppSchemaV2.versionIdentifier
    static let models = AppSchemaV2.models.map { $0 == Conversation.self ? AppSchemaV4.Conversation.self : $0 }
}
