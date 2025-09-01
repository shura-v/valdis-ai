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
    var id: UUID = UUID.null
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

    /// Update `sizeBytes` from the current `localPath` and return the new value.
    @discardableResult
    func refreshSizeFromDisk() -> Int64 {
        let s = getLocalUrl()?.size() ?? 0
        self.sizeBytes = s
        self.touch()
        return s
    }
}
