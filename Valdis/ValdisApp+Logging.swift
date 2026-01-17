import Foundation
import Logging

extension RealValdisApp {
    static func initializeLogging(level: Logger.Level = .debug) {
        #if DEBUG
        let buffer = LogCapture.shared
        #else
        let buffer: LogBuffer? = nil
        #endif
        LoggingSystem.bootstrap { label in
            var handler = MillisecondLogHandler(label: label, buffer: buffer)
            handler.logLevel = level
            return handler
        }
    }
}

final class LogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let maxLines: Int
    private var lines: [String] = []

    init(maxLines: Int) {
        self.maxLines = maxLines
    }

    func append(_ line: String) {
        let normalized = line.hasSuffix("\n") ? String(line.dropLast()) : line
        lock.lock()
        lines.append(normalized)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
        lock.unlock()
    }

    func snapshot(maxLines: Int? = nil) -> String {
        lock.lock()
        let limit = maxLines ?? self.maxLines
        let slice = lines.suffix(limit)
        let text = slice.joined(separator: "\n")
        lock.unlock()
        return text
    }
}

#if DEBUG
enum LogCapture {
    static let shared = LogBuffer(maxLines: 1000)
}
#endif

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
    private let buffer: LogBuffer?

    init(label: String, buffer: LogBuffer? = nil) {
        self.label = label
        self.buffer = buffer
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
        buffer?.append(line)
    }

    private func formatMetadata(_ metadata: Logger.Metadata) -> String {
        metadata
            .map { "\($0)=\($1)" }
            .sorted()
            .joined(separator: " ")
    }
}
