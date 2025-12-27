//
//  LastInstance.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//


import SwiftData
import Foundation

/// LastInstance — «липкая память» последнего выбранного инстанса для пары (capability, providerKind).
/// Зачем нужна:
/// - UI предзаполняет выбор инстанса при переключении провайдера
/// - НЕ влияет на запуск напрямую; активная конфигурация живёт в RoleSelection
/// Поля:
/// - lastInstanceId — ссылочный идентификатор на ProviderInstance.id (UUID)
/// - updatedAt — таймстемп для LWW/сортировок
/// Поведение:
/// - touch() обновляет updatedAt
/// - make(...) — удобная фабрика создания записи с таймстемпом
/// - touch() — обновляет updatedAt

@Model final class LastInstance {
    var id: UUID = IdGenerator.null
    var capabilityRaw: String = Capability.llm.rawValue
    var providerKindRaw: String = ProviderKind.ollama.rawValue
    var lastInstanceId: UUID = IdGenerator.null                      // ProviderInstance.id
    var metadataJSON: Data = Data()
    var updatedAt: Date = Date.init()

    var capability: Capability { get { .init(rawValue: capabilityRaw) ?? .llm } set { capabilityRaw = newValue.rawValue } }
    var providerKind: ProviderKind { get { .init(rawValue: providerKindRaw) ?? .ollama } set { providerKindRaw = newValue.rawValue } }


    init() {}

    // MARK: - Helpers
    static func make(
        capability: Capability,
        providerKind: ProviderKind,
        lastInstanceId: UUID = UUID()
    ) -> LastInstance {
        let x = LastInstance()
        x.id = UUID()
        x.capability = capability
        x.providerKind = providerKind
        x.lastInstanceId = lastInstanceId
        x.touch()
        return x
    }

    /// Update the modification timestamp
    func touch() { self.updatedAt = .now }
}
