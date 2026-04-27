//
//  InstallableResource.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//


import Foundation
import SwiftData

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
    var localPath: String = ""        // "" = нет; относительный путь от app-managed base path провайдера
    var sizeBytes: Int64 = 0
    var isComplete: Bool = true
    var metadataJSON: Data = Data()
    var updatedAt: Date = Date.init()

    /// Base directory for installable payloads of a given provider.
    /// For WhisperKit-backed providers this may be the app support root itself,
    /// letting the library keep its own `models/...` namespace.
    static func ensureBaseURL(
        capability: Capability,
        providerKind: ProviderKind
    ) -> URL {
        AppStoragePaths.installablesRootURL(
            capability: capability,
            providerKind: providerKind
        )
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


    /// Stores a path relative to the app-managed provider base.
    /// Calls `touch()` after updating.
    func setLocalPath(url: URL) {
        self.localPath = Self.relativeLocalPath(
            for: url,
            capability: capability,
            providerKind: providerKind
        ) ?? ""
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
            let fileURL = URL(fileURLWithPath: localPath)
            return fileURL
        }
        let base = Self.ensureBaseURL(capability: capability, providerKind: providerKind)
        let directoryURL = base.appendingPathComponent(localPath, isDirectory: true)
        let fileURL = base.appendingPathComponent(localPath, isDirectory: false)
        return fileURL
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

extension InstallableResource {
    static func relativeLocalPath(
        for url: URL,
        capability: Capability,
        providerKind: ProviderKind
    ) -> String? {
        let candidateURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let baseURL = ensureBaseURL(capability: capability, providerKind: providerKind)
            .standardizedFileURL
            .resolvingSymlinksInPath()

        #if os(iOS)
        if let legacyRelativePath = legacyAppSupportRelativePath(candidateURL) {
            return legacyRelativePath
        }
        #endif
        return relativePathIfUnderBase(candidateURL, baseURL: baseURL)
    }

    private static func relativePathIfUnderBase(_ candidateURL: URL, baseURL: URL) -> String? {
        let candidateComponents = candidateURL.pathComponents
        let baseComponents = baseURL.pathComponents
        guard candidateComponents.count >= baseComponents.count,
              candidateComponents.starts(with: baseComponents)
        else {
            return nil
        }

        let remainingComponents = candidateComponents.dropFirst(baseComponents.count)
        if remainingComponents.isEmpty {
            return "."
        }
        return remainingComponents.joined(separator: "/")
    }

    #if os(iOS)
    /// Accepts an absolute legacy path under `.../Library/Application Support/...`
    /// and returns the relative suffix after `Application Support`.
    private static func legacyAppSupportRelativePath(_ candidateURL: URL) -> String? {
        let components = candidateURL.pathComponents
        guard let applicationSupportIndex = components.lastIndex(of: "Application Support") else {
            return nil
        }
        let remainingComponents = components.dropFirst(applicationSupportIndex + 1)
        guard remainingComponents.isEmpty == false else {
            return "."
        }
        return remainingComponents.joined(separator: "/")
    }
    #endif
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
