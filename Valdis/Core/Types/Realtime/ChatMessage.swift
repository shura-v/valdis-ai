import Foundation

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable, Equatable {
        case user
        case assistant
    }

    enum State: Equatable, Codable {
        case idle
        case speaking
        case cancelling
        case error(String)

        private enum CodingKeys: String, CodingKey {
            case caseName
            case message
        }

        private enum CaseName: String, Codable {
            case idle
            case speaking
            case cancelling
            case error
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let caseName = try container.decode(CaseName.self, forKey: .caseName)

            switch caseName {
            case .idle:
                self = .idle
            case .speaking:
                self = .speaking
            case .cancelling:
                self = .cancelling
            case .error:
                let message = try container.decode(String.self, forKey: .message)
                self = .error(message)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)

            switch self {
            case .idle:
                try container.encode(CaseName.idle, forKey: .caseName)
            case .speaking:
                try container.encode(CaseName.speaking, forKey: .caseName)
            case .cancelling:
                try container.encode(CaseName.cancelling, forKey: .caseName)
            case .error(let message):
                try container.encode(CaseName.error, forKey: .caseName)
                try container.encode(message, forKey: .message)
            }
        }
    }

    let id: UUID
    let role: Role
    var text: String
    var state: State?

    init(role: Role, text: String, state: State? = nil, id: UUID = UUID()) {
        self.id = id
        self.role = role
        self.text = text
        self.state = state
    }
}

extension ChatMessage.State {
    var isActive: Bool {
        switch self {
        case .speaking, .cancelling:
            return true
        case .idle, .error:
            return false
        }
    }
}
