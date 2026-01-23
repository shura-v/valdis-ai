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

struct ModelProvisioningHandle: Sendable {
    var stream: AsyncStream<ProvisionEvent>
    var cancel: @Sendable () -> Void
}

protocol ModelProvisioning: Sendable {
    func downloadModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle
    func ensureModelAvailable(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle
    func pullModel(_ request: ModelProvisioningRequest) -> ModelProvisioningHandle
}
