import ComposableArchitecture
import Foundation

@Reducer
struct HttpConnectionsFeature {
    let storage: HttpConnectionStorageClient
    typealias Connection = HttpConnectionRepo.Connection

    @ObservableState
    struct State: Equatable {
        var connections: [Connection] = []
        var isBusy = false
        var storageError: AppError?
        var canModify: Bool { !isBusy && storageError == nil }
        @Presents var editor: HttpConnectionEditorFeature.State?
        @Presents var deleteAlert: AlertState<Action.DeleteConfirmation>?
    }

    enum Action: Equatable {
        case addTapped
        case editTapped(Connection.ID)
        case deleteTapped(Connection.ID)
        case deleteAlert(PresentationAction<DeleteConfirmation>)
        case editor(PresentationAction<HttpConnectionEditorFeature.Action>)
        case reload
        case loaded(Result<[Connection], AppError>)
        case mutationCommitted
        case mutationFailed(AppError)

        enum DeleteConfirmation: Equatable { case confirm(Connection.ID) }
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .reload:
                guard !state.isBusy else { return .none }
                state.isBusy = true
                state.storageError = nil
                return loadConnections()
            case let .loaded(result):
                state.isBusy = false
                switch result {
                case let .success(rows): state.connections = rows
                case let .failure(error): state.storageError = error
                }
            case .mutationCommitted:
                state.editor = nil
                state.storageError = nil
                return loadConnections()
            case let .mutationFailed(error):
                state.isBusy = false
                if state.editor != nil {
                    state.editor?.storageError = error
                } else {
                    state.storageError = error
                }
            case .addTapped:
                guard state.canModify else { return .none }
                state.editor = .init()
            case let .editTapped(id):
                guard state.canModify, let connection = state.connections.first(where: { $0.id == id }) else { return .none }
                state.editor = .init(connection: connection)
            case .editor(.presented(.cancelTapped)):
                guard !state.isBusy else { return .none }
                state.editor = nil
            case .editor(.presented(.saveTapped)):
                guard state.canModify else { return .none }
                state.editor?.storageError = nil
                guard let request = state.editor?.validatedSaveRequest() else { return .none }
                state.isBusy = true
                return mutate { try await storage.save(request) }
            case let .deleteTapped(id):
                guard state.canModify, let connection = state.connections.first(where: { $0.id == id }) else { return .none }
                state.deleteAlert = AlertState {
                    TextState("Delete HTTP connection?")
                } actions: {
                    ButtonState(role: .destructive, action: .confirm(id)) { TextState("Delete") }
                    ButtonState(role: .cancel) { TextState("Cancel") }
                } message: {
                    TextState(verbatim: connection.alias.nonEmpty ?? connection.baseURL)
                }
            case let .deleteAlert(.presented(.confirm(id))):
                guard state.canModify else { return .none }
                state.isBusy = true
                state.storageError = nil
                return mutate { try await storage.delete(id) }
            case .deleteAlert, .editor:
                break
            }
            return .none
        }
        .ifLet(\.$editor, action: \.editor) { HttpConnectionEditorFeature() }
        .ifLet(\.$deleteAlert, action: \.deleteAlert)
    }

    private func loadConnections() -> Effect<Action> {
        .run { send in
            do { await send(.loaded(.success(try await storage.list()))) }
            catch { await send(.loaded(.failure(AppError.from(error)))) }
        }
    }

    private func mutate(_ operation: @escaping @Sendable () async throws -> Void) -> Effect<Action> {
        .run { send in
            do {
                try await operation()
                await send(.mutationCommitted)
            } catch {
                await send(.mutationFailed(AppError.from(error)))
            }
        }
    }
}
