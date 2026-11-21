import ComposableArchitecture
import Foundation

@Reducer
struct HttpConnectionEditorFeature {
    typealias SaveRequest = HttpConnectionRepo.SaveRequest

    @ObservableState
    struct State: Equatable {
        let connectionID: UUID?
        let hasAPIKey: Bool
        var alias: String
        var apiType: LlmAPIType?
        var baseURL: String
        var apiKey = ""
        var removeAPIKey = false
        var validationMessage: String?
        var storageError: AppError?

        init(connection: HttpConnectionsFeature.Connection? = nil) {
            connectionID = connection?.id
            hasAPIKey = connection?.hasAPIKey ?? false
            alias = connection?.alias ?? ""
            apiType = connection?.apiType
            baseURL = connection?.baseURL ?? ""
        }

        mutating func validatedSaveRequest() -> SaveRequest? {
            guard let apiType else {
                validationMessage = "Choose an API type."
                return nil
            }
            let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let prefix = URLComponents(string: base, encodingInvalidCharacters: false),
                  (try? HttpLlmCapability.Configuration(apiType: apiType, baseURL: base)) != nil else {
                validationMessage = "Enter an absolute HTTP or HTTPS Base URL with a host."
                return nil
            }
            guard prefix.user == nil, prefix.password == nil, prefix.query == nil, prefix.fragment == nil else {
                validationMessage = "Use a Base URL without credentials, query, or fragment. Enter the key in API Key instead."
                return nil
            }
            validationMessage = nil
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let credential: SaveRequest.CredentialChange = if hasAPIKey && removeAPIKey {
                .remove
            } else if key.isEmpty {
                .unchanged
            } else {
                .replace(key)
            }
            return SaveRequest(
                id: connectionID, alias: alias.trimmingCharacters(in: .whitespacesAndNewlines),
                apiType: apiType, baseURL: base, credential: credential
            )
        }
    }

    enum Action: BindableAction, Equatable {
        case binding(BindingAction<State>)
        case saveTapped
        case cancelTapped
    }

    var body: some ReducerOf<Self> {
        BindingReducer()
    }
}
