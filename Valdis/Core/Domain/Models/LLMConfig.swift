import SwiftData
import Foundation

@Model
final class LLMConfig {
    var id: UUID = UUID()
    
    var kindRaw: String = LLMProviderKind.ollama.rawValue
    var kind: LLMProviderKind {
        get { LLMProviderKind(rawValue: kindRaw) ?? .ollama }
        set { kindRaw = newValue.rawValue }
    }
    
    var modelName: String = ""
    var baseURL: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    
    init(
        kind: LLMProviderKind,
        modelName: String,
        baseURL: String = "",
    ) {
        self.kindRaw = kind.rawValue
        self.modelName = modelName
        self.baseURL = baseURL
    }
    
    /// **Неперсистентный** список типов секретов, которые имеет смысл запрашивать для данного провайдера.
    /// Этот список может содержать как обязательные, так и опциональные учетные данные.
    /// Например, для некоторых провайдеров (например, Ollama) bearer токен не обязателен — поле может быть показано в UI, но разрешено оставлять его пустым.
    /// UI может по этому списку отрисовать нужные поля, а репозиторий — валидировать наличие секретов, если они действительно требуются.
    @Transient
    var requiredSecretsKinds: [SecretKind] {
        switch kind {
        case .ollama:
            // Ollama может работать локально без авторизации → bearer токен необязателен;
            // UI может показывать поле, но разрешать оставлять его пустым.
            return [.bearer]
        }
    }
}
