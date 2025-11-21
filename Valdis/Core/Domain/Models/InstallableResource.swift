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
    var localPath: String = ""        // "" = нет
    var sizeBytes: Int64 = 0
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
    /// For file URLs, stores a container-agnostic relative path prefixed with
    /// "Documents/" or "Library/Application Support/" whenever the file resides
    /// under those standard locations. Otherwise stores the absolute file path.
    /// For non-file URLs, stores `absoluteString`.
    /// Calls `touch()` after updating.
    func setLocalPath(url: URL) {
        if url.isFileURL {
            let fm = FileManager.default
            let path = url.path

            let docsBase = fm.urls(for: .documentDirectory, in: .userDomainMask).first?.path
            let appSupBase = try? fm.url(for: .applicationSupportDirectory,
                                         in: .userDomainMask,
                                         appropriateFor: nil,
                                         create: true).path

            if let base = docsBase, path.hasPrefix(base) {
                // Strip container-specific prefix and store relative to Documents
                var rel = String(path.dropFirst(base.count))
                if rel.hasPrefix("/") { rel.removeFirst() }
                self.localPath = rel.isEmpty ? "Documents" : "Documents/" + rel
            } else if let base = appSupBase, path.hasPrefix(base) {
                // Strip prefix and store relative to Application Support
                var rel = String(path.dropFirst(base.count))
                if rel.hasPrefix("/") { rel.removeFirst() }
                self.localPath = rel.isEmpty ? "Library/Application Support"
                                             : "Library/Application Support/" + rel
            } else {
                // Fallback: store absolute path
                self.localPath = path
            }
        } else {
            self.localPath = url.absoluteString
        }
        self.touch()
    }

    /// Returns a URL built from the stored `localPath`.
    /// If `localPath` is absolute (starts with "/"), returns that file URL as-is.
    /// If it starts with "Documents/" or equals "Documents", resolves against the
    /// current container's Documents directory. If it starts with
    /// "Library/Application Support/" (or equals it), resolves against the current
    /// Application Support directory. Otherwise, attempts URL(string:), and as a
    /// last resort resolves relative to Documents.
    func getLocalUrl() -> URL? {
        if localPath.isEmpty { return nil }

        // Absolute file path stays absolute
        if localPath.hasPrefix("/") {
            return URL(fileURLWithPath: localPath)
        }

        // Documents-relative
        if localPath == "Documents" || localPath.hasPrefix("Documents/") {
            let rel = String(localPath.dropFirst("Documents".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                return rel.isEmpty ? base : base.appendingPathComponent(rel, isDirectory: false)
            }
            return nil
        }

        // Application Support-relative
        if localPath == "Library/Application Support" || localPath.hasPrefix("Library/Application Support/") {
            let rel = String(localPath.dropFirst("Library/Application Support".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
                return rel.isEmpty ? base : base.appendingPathComponent(rel, isDirectory: false)
            }
            return nil
        }

        // Try as a regular (possibly remote) URL
        if let url = URL(string: localPath), url.scheme != nil {
            return url
        }

        // Fallback: treat as path relative to Documents
        if let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            return base.appendingPathComponent(localPath, isDirectory: false)
        }

        // Last resort
        return URL(fileURLWithPath: localPath)
    }

    /// Update `sizeBytes` from the current `localPath` and return the new value.
    @discardableResult
    func refreshSizeFromDisk() -> Int64 {
        let s = getLocalUrl()?.size() ?? 0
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
    var updatedAt: Date

    var isInstalled: Bool { sizeBytes > 0 && localPath.isEmpty == false }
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
            updatedAt: updatedAt
        )
    }
}
