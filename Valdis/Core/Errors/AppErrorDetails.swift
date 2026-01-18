import Foundation

struct AppErrorDetails: Equatable, Sendable {
    var entries: [String: String]

    init(_ entries: [String: String] = [:]) {
        self.entries = entries
    }

    var isEmpty: Bool {
        entries.isEmpty
    }

    var formattedDescription: String {
        entries
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
    }
}
