import Foundation
import Logging

extension RealValdisApp {
    static func initializeLogging(level: Logger.Level = .debug) {
        LoggingSystem.bootstrap { label in
            var handler = MillisecondLogHandler(label: label)
            handler.logLevel = level
            return handler
        }
    }
}

private struct MillisecondLogHandler: LogHandler {
    private enum Timestamp {
        static func now() -> String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            formatter.timeZone = .current
            return formatter.string(from: Date())
        }
    }

    private struct StderrStream: TextOutputStream {
        mutating func write(_ string: String) {
            fputs(string, stderr)
        }
    }

    let label: String
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]
    private var stream = StderrStream()

    init(label: String) {
        self.label = label
    }

    subscript(metadataKey metadataKey: String) -> Logger.Metadata.Value? {
        get { metadata[metadataKey] }
        set { metadata[metadataKey] = newValue }
    }

    func log(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        guard level >= logLevel else { return }

        var combined = self.metadata
        if let metadata {
            combined.merge(metadata) { _, new in new }
        }

        var line = "\(Timestamp.now()) \(level.rawValue) \(label): \(message)"
        if combined.isEmpty == false {
            line += " \(formatMetadata(combined))"
        }
        line += "\n"

        var stream = stream
        stream.write(line)
    }

    private func formatMetadata(_ metadata: Logger.Metadata) -> String {
        metadata
            .map { "\($0)=\($1)" }
            .sorted()
            .joined(separator: " ")
    }
}
