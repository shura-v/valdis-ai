import Logging

extension Logger.MetadataValue {
    static func optionalString(_ value: String?) -> Logger.MetadataValue {
        if let value { return .string(value) }
        return .string("<nil>")
    }
}
