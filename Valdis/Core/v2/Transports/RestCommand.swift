import Foundation

struct RestCommand: Equatable, Sendable {
    enum Method: String, Equatable, Sendable {
        case get
        case post
        case delete
        case put
        case patch
    }

    var identifier: UUID
    var path: String
    var method: Method
    var headers: [String: String]
    var body: Data?

    init(
        identifier: UUID,
        path: String,
        method: Method,
        headers: [String: String] = [:],
        body: Data? = nil
    ) {
        self.identifier = identifier
        self.path = path
        self.method = method
        self.headers = headers
        self.body = body
    }
}
