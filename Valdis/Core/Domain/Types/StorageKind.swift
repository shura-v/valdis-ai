//
//  StorageKind.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

public enum StorageKind: String, Codable, Hashable, Sendable, CaseIterable {
    /// Лежит в Application Support, полностью менеджится приложением
    case appSupport
    /// На устройстве, но вне твоего sandbox (системные ресурсы / Apple TTS)
    case system
    /// Локально, но менеджит другой провайдер (например, Ollama со своей папкой)
    case providerLocal
    /// Поставляется в бандле (read-only)
    case bundled
    /// Ресурс на удалённом сервере (скачивание/стриминг)
    case remote
}

public extension StorageKind {
    var isOnDevice: Bool { self != .remote }
    var isAppManaged: Bool { self == .appSupport || self == .bundled }
    var isDeletableByApp: Bool { self == .appSupport || self == .bundled }
    var requiresDownload: Bool { self == .appSupport || self == .providerLocal }
    var diskUsageQueryable: Bool { self == .appSupport || self == .providerLocal }
}
