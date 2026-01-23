//
//  InstallableResource.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//


import SwiftData
import Foundation

/// InstallableResource — девайсная запись о скачиваемом артефакте (сейчас: STT-модели Whisper).
/// Зачем нужна:
/// - хранит путь локальной установки и метаданные (sizeBytes) по стабильному resourceID провайдера
/// - помогает UI возобновлять загрузки и валидировать доступность перед запуском
/// Поля:
/// - capabilityRaw / providerKindRaw — доменные типы в raw-строках (для фильтров)
/// - resourceID — канонический ID варианта у провайдера (а не путь/UUID)
/// - localPath / sizeBytes — состояние установки
/// - updatedAt — таймстемп изменения (обновляется touch())
/// Принцип работы:
/// - LastResource синкается и хранит resourceID + параметры
/// - InstallableResource локален и хранит только файловое состояние по тому же resourceID

@Model final class InstallableResource { // локально, для скачиваемых артефактов (сейчас STT)
    var id: UUID = IdGenerator.null
    var capabilityRaw: String = Capability.stt.rawValue
    var providerKindRaw: String = ProviderKind.whisper.rawValue
    var resourceID: String = ""       // канонический id варианта
    var localPath: String = ""        // "" = нет; относительный путь от App Support
    var sizeBytes: Int64 = 0
    var isComplete: Bool = true
    var metadataJSON: Data = Data()
    var updatedAt: Date = Date.init()

    /// Base directory for installable payloads of a given capability/provider.
    static func ensureBaseURL(
        capability: Capability,
        providerKind: ProviderKind
    ) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = base
            .appendingPathComponent("providers_data", isDirectory: true)
            .appendingPathComponent(capability.rawValue, isDirectory: true)
            .appendingPathComponent(providerKind.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func modelFolder(
        capability: Capability = .stt,
        providerKind: ProviderKind = .whisper
    ) -> URL {
        ensureBaseURL(capability: capability, providerKind: providerKind)
    }

    var capability: Capability { get { .init(rawValue: capabilityRaw) ?? .stt } set { capabilityRaw = newValue.rawValue } }
    var providerKind: ProviderKind { get { .init(rawValue: providerKindRaw) ?? .whisper } set { providerKindRaw = newValue.rawValue } }


    init() {}

    // MARK: - Helpers
    static func make(
        capability: Capability = .stt,
        providerKind: ProviderKind = .whisper,
        resourceID: String
    ) -> InstallableResource {
        let x = InstallableResource()
        x.id = UUID()
        x.capability = capability
        x.providerKind = providerKind
        x.resourceID = resourceID
        x.localPath = ""
        x.sizeBytes = 0
        x.touch()
        return x
    }

    /// Update the modification timestamp
    func touch() { self.updatedAt = .now }


    /// Set local path from a URL.
    /// Calls `touch()` after updating.
    func setLocalPath(url: URL) {
        let candidateURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let baseURL = Self.ensureBaseURL(capability: capability, providerKind: providerKind)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let candidateComponents = candidateURL.pathComponents
        let baseComponents = baseURL.pathComponents

        if candidateComponents.count >= baseComponents.count,
            candidateComponents.starts(with: baseComponents)
        {
            let remainingComponents = candidateComponents.dropFirst(baseComponents.count)
            if remainingComponents.isEmpty {
                // Path points exactly to base; keep absolute to avoid empty relative.
                self.localPath = candidateURL.path
            } else {
                let relativePath = remainingComponents.joined(separator: "/")
                self.localPath = relativePath
            }
        } else {
            // Fallback for paths outside our base; keep absolute so legacy entries remain accessible.
            self.localPath = candidateURL.path
        }
        self.touch()
    }

    /// Returns a URL built from the stored `localPath`.
    func getLocalUrl() -> URL? {
        getLocalUrl(allowIncomplete: false)
    }

    /// Returns a URL for cleanup even if the download is incomplete.
    func getLocalUrlForMaintenance() -> URL? {
        getLocalUrl(allowIncomplete: true)
    }

    private func getLocalUrl(allowIncomplete: Bool) -> URL? {
        if allowIncomplete == false, isComplete == false {
            return nil
        }
        guard !localPath.isEmpty else { return nil }
        if localPath.hasPrefix("/") {
            let directoryURL = URL(fileURLWithPath: localPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: directoryURL.path) {
                return directoryURL
            }
            return URL(fileURLWithPath: localPath)
        }
        let base = Self.ensureBaseURL(capability: capability, providerKind: providerKind)
        let directoryURL = base.appendingPathComponent(localPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: directoryURL.path) {
            return directoryURL
        }
        return base.appendingPathComponent(localPath, isDirectory: false)
    }

    /// Update `sizeBytes` from the current `localPath` and return the new value.
    @discardableResult
    func refreshSizeFromDisk(allowIncomplete: Bool = false) -> Int64 {
        let url = allowIncomplete ? getLocalUrlForMaintenance() : getLocalUrl()
        let s = url?.size() ?? 0
        self.sizeBytes = s
        self.touch()
        return s
    }
}

struct InstallableResourceSnapshot: Equatable, Sendable {
    var id: UUID
    var capability: Capability
    var providerKind: ProviderKind
    var resourceID: String
    var localPath: String
    var sizeBytes: Int64
    var isComplete: Bool
    var updatedAt: Date

    var isInstalled: Bool { isComplete && sizeBytes > 0 && localPath.isEmpty == false }
}

extension InstallableResource {
    func toSnapshot() -> InstallableResourceSnapshot {
        InstallableResourceSnapshot(
            id: id,
            capability: capability,
            providerKind: providerKind,
            resourceID: resourceID,
            localPath: localPath,
            sizeBytes: sizeBytes,
            isComplete: isComplete,
            updatedAt: updatedAt
        )
    }
}
