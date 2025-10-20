//
//  WorkflowRootPlaceholders.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture

@Reducer
struct WorkflowEnvironmentFeature {
    @ObservableState
    struct State: Equatable {}

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case placeholder
    }

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}

@Reducer
struct WorkflowLLMFeature {
    @ObservableState
    struct State: Equatable {}

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case placeholder
    }

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}

@Reducer
struct WorkflowTTSFeature {
    @ObservableState
    struct State: Equatable {}

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case placeholder
    }

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}

@Reducer
struct WorkflowSTTFeature {
    @ObservableState
    struct State: Equatable {}

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case placeholder
    }

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}

@Reducer
struct WorkflowRealtimeServerFeature {
    @ObservableState
    struct State: Equatable {}

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case placeholder
    }

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}

@Reducer
struct WorkflowLegacyBridgeFeature {
    @ObservableState
    struct State: Equatable {}

    @CasePathable
    enum Action: Equatable {
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable, Sendable {
        case placeholder
    }

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}
