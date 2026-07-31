import Foundation
import XCTest
@testable import Valdis

final class WhisperSttCapabilityHealthTests: XCTestCase {
    func testCompleteNonemptyLocalInstallableIsReadyWithoutRemoteCall() async throws {
        let resourceID = "local-model"
        let modelURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("whisper-health-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: modelURL, withIntermediateDirectories: true)
        try Data([0x01]).write(to: modelURL.appendingPathComponent("model.bin"))
        defer { try? FileManager.default.removeItem(at: modelURL) }

        let probe = WhisperHealthProbe()
        let capability = makeCapability(
            installable: makeInstallableSnapshot(
                resourceID: resourceID,
                localPath: modelURL.path,
                isComplete: true
            ),
            localURL: modelURL,
            probe: probe,
            remoteModels: {
                await probe.recordRemoteCall()
                return ["remote-model"]
            }
        )

        let health = try await capability.health(resourceID: resourceID)

        XCTAssertEqual(health, .ready)
        let remoteCallCount = await probe.remoteCallCount()
        XCTAssertEqual(remoteCallCount, 0)
        let lookups = await probe.recordedLookups()
        XCTAssertEqual(
            lookups,
            [
                .snapshot(.stt, .whisper, resourceID),
                .localURL(.stt, .whisper, resourceID),
            ]
        )
    }

    func testIncompleteInstallableInConfirmedRemoteCatalogRequiresProvisioning() async throws {
        let resourceID = "remote-model"
        let probe = WhisperHealthProbe()
        let capability = makeCapability(
            installable: makeInstallableSnapshot(
                resourceID: resourceID,
                localPath: "/incomplete/model",
                isComplete: false
            ),
            localURL: URL(fileURLWithPath: "/incomplete/model"),
            probe: probe,
            remoteModels: {
                await probe.recordRemoteCall()
                return [resourceID]
            }
        )

        let health = try await capability.health(resourceID: resourceID)

        XCTAssertEqual(health, .requiresProvisioning)
        let remoteCallCount = await probe.remoteCallCount()
        XCTAssertEqual(remoteCallCount, 1)
        let lookups = await probe.recordedLookups()
        XCTAssertEqual(lookups, [.snapshot(.stt, .whisper, resourceID)])
    }

    func testMissingInstallableAbsentFromConfirmedRemoteCatalogIsUnavailable() async throws {
        let resourceID = "removed-model"
        let probe = WhisperHealthProbe()
        let capability = makeCapability(
            installable: nil,
            localURL: nil,
            probe: probe,
            remoteModels: {
                await probe.recordRemoteCall()
                return ["another-model"]
            }
        )

        let health = try await capability.health(resourceID: resourceID)

        XCTAssertEqual(health, .unavailable)
        let remoteCallCount = await probe.remoteCallCount()
        XCTAssertEqual(remoteCallCount, 1)
    }

    func testRemoteNetworkErrorRemainsAppError() async throws {
        let networkError = AppError(
            code: .network(.unreachable),
            details: AppErrorDetails(["provider_reason": "catalog failed"])
        )
        let probe = WhisperHealthProbe()
        let capability = makeCapability(
            installable: nil,
            localURL: nil,
            probe: probe,
            remoteModels: {
                await probe.recordRemoteCall()
                throw networkError
            }
        )

        do {
            _ = try await capability.health(resourceID: "remote-model")
            XCTFail("Expected network error")
        } catch let error as AppError {
            XCTAssertEqual(error, networkError)
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }

        let remoteCallCount = await probe.remoteCallCount()
        XCTAssertEqual(remoteCallCount, 1)
    }

    func testUnsupportedStorageKindReturnsControlledErrorWithoutLookup() async throws {
        let probe = WhisperHealthProbe()
        let service = makeModelService {
            await probe.recordRemoteCall()
            XCTFail("Remote catalog should not be queried for unsupported storage")
            return []
        }
        let capability = WhisperSttCapability(
            snapshot: makeProviderSnapshot(kind: .apple),
            service: service,
            installables: .unimplemented
        )

        do {
            _ = try await capability.health(resourceID: "system-resource")
            XCTFail("Expected unsupported storage error")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .stt(.capabilityUnavailable))
            XCTAssertEqual(error.details?.entries["provider_kind"], ProviderKind.apple.rawValue)
            XCTAssertEqual(error.details?.entries["storage_kind"], StorageKind.system.rawValue)
            XCTAssertEqual(error.details?.entries["expected_storage_kind"], StorageKind.appSupport.rawValue)
        } catch {
            XCTFail("Expected AppError, got \(error)")
        }

        let remoteCallCount = await probe.remoteCallCount()
        XCTAssertEqual(remoteCallCount, 0)
    }

    private func makeCapability(
        installable: InstallableResourceSnapshot?,
        localURL: URL?,
        probe: WhisperHealthProbe,
        remoteModels: @escaping @Sendable () async throws -> Set<String>
    ) -> WhisperSttCapability {
        WhisperSttCapability(
            snapshot: makeProviderSnapshot(kind: .whisper),
            service: makeModelService(remoteModels: remoteModels),
            installables: makeInstallables(
                installable: installable,
                localURL: localURL,
                probe: probe
            )
        )
    }

    private func makeProviderSnapshot(kind: ProviderKind) -> ProviderSnapshot {
        ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: kind,
            label: kind.label,
            baseURL: ""
        )
    }

    private func makeInstallableSnapshot(
        resourceID: String,
        localPath: String,
        isComplete: Bool
    ) -> InstallableResourceSnapshot {
        InstallableResourceSnapshot(
            id: UUID(),
            capability: .stt,
            providerKind: .whisper,
            resourceID: resourceID,
            localPath: localPath,
            sizeBytes: isComplete ? 1 : 0,
            isComplete: isComplete,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func makeInstallables(
        installable: InstallableResourceSnapshot?,
        localURL: URL?,
        probe: WhisperHealthProbe
    ) -> StorageInstallablesClient {
        StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { capability, kind, resourceID in
                await probe.record(.localURL(capability, kind, resourceID))
                return localURL
            },
            snapshot: { capability, kind, resourceID in
                await probe.record(.snapshot(capability, kind, resourceID))
                return installable
            },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }

    private func makeModelService(
        remoteModels: @escaping @Sendable () async throws -> Set<String>
    ) -> WhisperSttCapability.ModelService {
        WhisperSttCapability.ModelService(
            loadSupport: {
                let models = try await remoteModels().sorted()
                return STTModelSupport(
                    defaultModel: models.first ?? "",
                    supportedModels: models
                )
            },
            download: { _, _, _ in
                XCTFail("Model download should not be used for health")
                return URL(fileURLWithPath: "/unused")
            }
        )
    }
}

private enum WhisperHealthLookup: Equatable, Sendable {
    case snapshot(Capability, ProviderKind, String)
    case localURL(Capability, ProviderKind, String)
}

private actor WhisperHealthProbe {
    private var lookups: [WhisperHealthLookup] = []
    private var remoteCalls = 0

    func record(_ lookup: WhisperHealthLookup) {
        lookups.append(lookup)
    }

    func recordRemoteCall() {
        remoteCalls += 1
    }

    func recordedLookups() -> [WhisperHealthLookup] {
        lookups
    }

    func remoteCallCount() -> Int {
        remoteCalls
    }
}
