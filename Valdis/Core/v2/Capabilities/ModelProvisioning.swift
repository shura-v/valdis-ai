import Foundation

struct ModelProvisioningRequest: Equatable, Sendable {
    var modelID: String
    var variant: String?
    var metadata: [String: JSONValue]

    init(modelID: String, variant: String? = nil, metadata: [String: JSONValue] = [:]) {
        self.modelID = modelID
        self.variant = variant
        self.metadata = metadata
    }
}

protocol ModelProvisioning: Sendable {
    func downloadModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent>
    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent>
    func pullModel(_ request: ModelProvisioningRequest) -> AsyncStream<ProvisionEvent>
}
