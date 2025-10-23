import Foundation

struct ProvisionProgress: Equatable, Sendable {
    var completedUnitCount: Int64?
    var totalUnitCount: Int64?
    var fractionCompleted: Double?

    init(
        completedUnitCount: Int64? = nil,
        totalUnitCount: Int64? = nil,
        fractionCompleted: Double? = nil
    ) {
        self.completedUnitCount = completedUnitCount
        self.totalUnitCount = totalUnitCount
        self.fractionCompleted = fractionCompleted
    }
}

struct ProvisionedModel: Equatable, Sendable {
    var location: URL?
    var sizeInBytes: Int64?

    init(location: URL? = nil, sizeInBytes: Int64? = nil) {
        self.location = location
        self.sizeInBytes = sizeInBytes
    }
}

enum ProvisionEvent: Equatable, Sendable {
    case started
    case progress(ProvisionProgress)
    case completed(ProvisionedModel)
    case failed(ProviderError)
    case cancelled
}
