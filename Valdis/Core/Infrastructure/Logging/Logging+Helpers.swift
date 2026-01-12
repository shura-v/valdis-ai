import CryptoKit
import Foundation
import Logging

extension Logger.MetadataValue {
    static func optionalString(_ value: String?) -> Logger.MetadataValue {
        if let value { return .string(value) }
        return .string("<nil>")
    }
}

struct LogPayloadSummary: Sendable {
    let metadata: Logger.Metadata
    let preview: String?
}

enum LogRedactor {
    private static let prefixByteCount = 64
    private static let maxPreviewLength = 256

    #if DEBUG
    static let unsafeLogsEnabled: Bool = ProcessInfo.processInfo.environment["UNSAFE_LOGS"] == "1"
    #else
    static let unsafeLogsEnabled: Bool = false
    #endif

    static func summarize(
        _ data: Data,
        includePreview: Bool = unsafeLogsEnabled,
        maxPreview: Int = maxPreviewLength
    ) -> LogPayloadSummary {
        var metadata: Logger.Metadata = [
            "payloadBytes": .stringConvertible(data.count),
            "payloadSHA256": .string(sha256Hex(data)),
            "payloadPrefixHex": .string(prefixHex(data, count: prefixByteCount))
        ]

        if let string = String(data: data, encoding: .utf8) {
            metadata["contentChars"] = .stringConvertible(string.count)
        }

        if let keys = jsonKeys(from: data), keys.isEmpty == false {
            let limited = keys.prefix(16)
            metadata["payloadKeys"] = .array(limited.map { .string($0) })
        }

        var preview: String?
        if includePreview, let string = String(data: data, encoding: .utf8) {
            preview = truncate(string, maxLength: maxPreview)
            metadata["payloadPreview"] = .string(preview ?? "")
        }

        return LogPayloadSummary(metadata: metadata, preview: preview)
    }

    static func truncate(_ value: String, maxLength: Int = maxPreviewLength) -> String {
        guard value.count > maxLength else { return value }
        let prefix = value.prefix(maxLength)
        return "\(prefix)..."
    }

    private static func jsonKeys(from data: Data) -> [String]? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data),
            let dict = object as? [String: Any]
        else { return nil }
        return dict.keys.sorted()
    }

    private static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.compactMap { String(format: "%02x", $0) }.joined()
    }

    private static func prefixHex(_ data: Data, count: Int) -> String {
        guard data.isEmpty == false else { return "" }
        let prefix = data.prefix(count)
        return prefix.map { String(format: "%02x", $0) }.joined()
    }
}
