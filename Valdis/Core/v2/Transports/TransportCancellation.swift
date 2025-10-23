import Foundation

enum TransportCancellation: Hashable, Sendable {
    case session
    case provisioning
    case command(UUID)
}
