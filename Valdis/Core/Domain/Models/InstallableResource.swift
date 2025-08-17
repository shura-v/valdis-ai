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
    var id: UUID = UUID()
    var capabilityRaw: String = Capability.stt.rawValue
    var providerKindRaw: String = ProviderKind.whisper.rawValue
    var resourceID: String = ""       // канонический id варианта
    var localPath: String = ""        // "" = нет
    var sizeBytes: Int64 = 0
    var updatedAt: Date = Date.init()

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


    /// Set local path from a URL. For file URLs stores `.path`, otherwise stores `absoluteString`.
    /// Calls `touch()` after updating.
    func setLocalPath(url: URL) {
        if url.isFileURL {
            self.localPath = url.path
        } else {
            self.localPath = url.absoluteString
        }
        self.touch()
    }

    /// Returns a URL built from the stored localPath.
    /// If `localPath` looks like a file system path, returns a file URL; otherwise tries URL(string:).
    func getLocalUrl() -> URL? {
        if localPath.isEmpty { return nil }
        if localPath.hasPrefix("/") {
            return URL(fileURLWithPath: localPath)
        } else {
            return URL(string: localPath)
        }
    }

    /// Compute size for the path in `localPath` without mutating the model.
    /// - If it points to a regular file, returns its (allocated) size.
    /// - If it points to a directory, walks it and sums the sizes of regular files.
    /// - Symlinks are skipped to avoid double counting. Returns 0 on any error.
    func computeLocalSizeBytes() -> Int64 {
        guard let url = getLocalUrl(), url.isFileURL else { return 0 }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        // Fast path: single file
        if !isDir.boolValue {
            do {
                let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
                let values = try url.resourceValues(forKeys: keys)
                if let alloc = values.totalFileAllocatedSize ?? values.fileAllocatedSize { return Int64(alloc) }
                if let size = values.fileSize { return Int64(size) }
                let attrs = try fm.attributesOfItem(atPath: url.path)
                return (attrs[.size] as? NSNumber)?.int64Value ?? 0
            } catch {
                return 0
            }
        }

        // Directory: enumerate and sum regular files, skip symlinks
        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        let options: FileManager.DirectoryEnumerationOptions = [
            .skipsHiddenFiles
        ]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: resourceKeys,
            options: options
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            do {
                let values = try fileURL.resourceValues(forKeys: Set(resourceKeys))
                if values.isSymbolicLink == true { continue }
                if values.isRegularFile != true { continue }
                if let alloc = values.totalFileAllocatedSize ?? values.fileAllocatedSize {
                    total &+= Int64(alloc)
                } else if let size = values.fileSize {
                    total &+= Int64(size)
                } else {
                    let attrs = try fm.attributesOfItem(atPath: fileURL.path)
                    if let n = (attrs[.size] as? NSNumber)?.int64Value { total &+= n }
                }
            } catch {
                // Ignore individual item errors and continue
                continue
            }
        }
        return total
    }

    /// Update `sizeBytes` from the current `localPath` and return the new value.
    @discardableResult
    func refreshSizeFromDisk() -> Int64 {
        let s = computeLocalSizeBytes()
        self.sizeBytes = s
        self.touch()
        return s
    }
}
