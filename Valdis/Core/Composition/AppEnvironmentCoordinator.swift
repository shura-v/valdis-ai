//
//  AppEnvironmentCoordinator.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-16.
//

import ComposableArchitecture
import Foundation

@MainActor
final class AppEnvironmentCoordinator: ObservableObject {
    let realtimeServerStore: StoreOf<RealtimeServerFeature>

    init(
        realtimeServerWorkflow: RealtimeServerWorkflowClient,
        connectionContext: RealtimeServerConnectionContext,
        appSettingsStore: StoreOf<AppSettingsFeature>
    ) {
        let realtimeServerStore = Store(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        } withDependencies: {
            $0.realtimeServerWorkflow = realtimeServerWorkflow
            $0.realtimeServerConnection = .live(context: connectionContext)
            $0.appSettings = .live(store: appSettingsStore)
        }

        self.realtimeServerStore = realtimeServerStore

        Task<Void, Never> { [realtimeServerStore] in
            await realtimeServerStore.send(.task).finish()
        }
    }

    func handleAppear() {
        Task<Void, Never> { [realtimeServerStore] in
            await realtimeServerStore.send(.onAppear).finish()
        }
    }

    func handleDisappear() {
        Task<Void, Never> { [realtimeServerStore] in
            await realtimeServerStore.send(.onDisappear).finish()
        }
    }
}
