//
//  LastResource.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import SwiftData
import Foundation

/// LastResource — «липкая память» для выбранного ресурса в рамках конкретного инстанса.
/// Зачем нужна:
/// - хранит последний ресурс (модель/язык TTS) и его параметры для данного ProviderInstance (например, голос TTS)
/// - используется UI для предзаполнения при переключениях; НЕ влияет на запуск напрямую
/// Поля:
/// - instanceId — ссылочный идентификатор на ProviderInstance.id (UUID)
/// - resourceID — стабильный ID ресурса у провайдера (а не локальный путь/UUID)
/// - paramsJSON — сериализованные параметры под ресурс
/// - updatedAt — таймстемп для LWW/сортировок
/// Принцип работы:
/// - активная конфигурация живёт в RoleSelection; LastResource — только подсказка (draft)

@Model final class LastResource {
    var id: UUID = IdGenerator.null
    var instanceId: UUID = IdGenerator.null     // ProviderInstance.id
    var resourceID: String = ""       // канонический id (напр. whisper-large-v3_turbo_954MB)
    var paramsJSON: Data = Data.init()
    var metadataJSON: Data = Data()
    var updatedAt: Date = Date.init()

    init() {}

    // MARK: - Factory (no existential types)
    static private func make(
        instanceId: UUID,
        resourceID: String = "",
        paramsJSON: Data?
    ) -> LastResource {
        let x = LastResource()
        x.id = UUID()
        x.instanceId = instanceId
        x.resourceID = resourceID
        x.paramsJSON = paramsJSON ?? Data()
        x.touch()
        return x
    }

    static func make(
        instanceId: UUID,
        resourceID: String = "",
    ) -> LastResource {
        return make(instanceId: instanceId, resourceID: resourceID, paramsJSON: Data())
    }

    /// Update paramsJSON from raw Data
    func setParamsJSON(_ data: Data) {
        self.paramsJSON = data
        self.touch()
    }

    func clearParams() {
        self.paramsJSON = .init()
        self.touch()
    }

    /// Update paramsJSON from any Encodable
    func setParams<T: Encodable>(_ value: T) {
        let enc = JSONEncoder()
        if let data = try? enc.encode(value) {
            setParamsJSON(data)
        }
    }

    /// Decode params JSON into requested type
    func decodeParams<T: Decodable>(_ type: T.Type) -> T? {
        let dec = JSONDecoder()
        return try? dec.decode(T.self, from: self.paramsJSON)
    }

    /// Update the modification timestamp
    func touch() { self.updatedAt = .now }
}

struct LastResourceSnapshot: Equatable, Sendable {
    var instanceId: UUID
    var resourceID: String
    var paramsJSON: Data
    var updatedAt: Date

    func decodeParams<T: Decodable>(_ type: T.Type) -> T? {
        guard paramsJSON.isEmpty == false else { return nil }
        return try? JSONDecoder().decode(T.self, from: paramsJSON)
    }
}

extension LastResource {
    func toSnapshot() -> LastResourceSnapshot {
        LastResourceSnapshot(
            instanceId: instanceId,
            resourceID: resourceID,
            paramsJSON: paramsJSON,
            updatedAt: updatedAt
        )
    }
}
