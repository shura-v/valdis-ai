//
//  RoleSelection.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import SwiftData
import Foundation


/// RoleSelection — активная конфигурация выбранной роли (LLM/STT/TTS/History).
/// Зачем нужна:
/// - единый источник правды для запуска (какой instance + какой ресурс + параметры)
/// - одна запись на каждую capability (llm, stt, tts, history)
/// Поля:
/// - instanceId — ссылочный идентификатор на ProviderInstance.id (UUID)
/// - resourceID — стабильный ID ресурса у провайдера (модель/язык TTS), а не локальный путь
/// - paramsJSON — сериализованные параметры под выбранный ресурс (temperature, language, pitch и т.п.)
/// - updatedAt — таймстемп для LWW/сортировок; обновляется через touch()
/// Принцип работы:
/// - UI может предзаполнять выбор через LastInstance/LastResource, но RoleSelection меняется
///   только по явному действию пользователя (Apply/Start).
@Model
final class RoleSelection {
    var id: UUID = IdGenerator.null
    var capabilityRaw: String = Capability.llm.rawValue   // одна запись на роль
    var instanceId: UUID = IdGenerator.null                      // ProviderInstance.id
    var resourceID: String = ""                           // модель/язык TTS
    var paramsJSON: Data = Data.init()                    // длина контекста/текущий голос итд.
    var metadataJSON: Data = Data()
    var updatedAt: Date = Date.init()

    var capability: Capability { get { .init(rawValue: capabilityRaw) ?? .llm } set { capabilityRaw = newValue.rawValue } }

    init() {}

    // MARK: - Helpers
    static func make(
        capability: Capability,
        instanceId: UUID,
        resourceID: String = "",
        params: (any Encodable)? = nil
    ) -> RoleSelection {
        let x = RoleSelection()
        x.id = UUID()
        x.capability = capability
        x.instanceId = instanceId
        x.resourceID = resourceID
        if let params { x.setParams(params) }
        x.touch()
        return x
    }

    /// Update the params JSON from any Encodable struct
    func setParams<T: Encodable>(_ value: T) {
        let enc = JSONEncoder()
        if let data = try? enc.encode(value) {
            self.paramsJSON = data
            self.touch()
        }
    }

    /// Decode params JSON into requested type
    func decodeParams<T: Decodable>(_ type: T.Type) -> T? {
        let dec = JSONDecoder()
        return try? dec.decode(T.self, from: self.paramsJSON)
    }

    /// Update the modification timestamp
    func touch() { self.updatedAt = .now }

    /// Clear current selection (keeps capability & instance binding)
    func clearSelection() {
        self.resourceID = ""
        self.paramsJSON = Data()
        self.touch()
    }
}


struct RoleSelectionSnapshot<P: Codable & Sendable & Equatable>: Sendable, Equatable {
    let instanceId: UUID
    let resourceID: String
    let params: P?
    let updatedAt: Date

    init(
        instanceId: UUID,
        resourceID: String,
        params: P?,
        updatedAt: Date
    ) {
        self.instanceId = instanceId
        self.resourceID = resourceID
        self.params = params
        self.updatedAt = updatedAt
    }
}


struct RoleSelectionRecord: Equatable, Sendable {
    let capability: Capability
    let instanceId: UUID
    let resourceID: String
    let paramsJSON: Data
    let updatedAt: Date

    init(
        capability: Capability,
        instanceId: UUID,
        resourceID: String,
        paramsJSON: Data,
        updatedAt: Date
    ) {
        self.capability = capability
        self.instanceId = instanceId
        self.resourceID = resourceID
        self.paramsJSON = paramsJSON
        self.updatedAt = updatedAt
    }
}
