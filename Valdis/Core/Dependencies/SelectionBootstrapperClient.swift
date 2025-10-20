//
//  SelectionBootstrapperClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct SelectionBootstrapperClient: Sendable {
    var bootstrapSelectionsIfNeeded: @Sendable () async -> Void
}

extension SelectionBootstrapperClient {
    static func live(bootstrapper: SelectionBootstrapper) -> Self {
        Self(
            bootstrapSelectionsIfNeeded: {
                await bootstrapper.bootstrapSelectionsIfNeeded()
            }
        )
    }
}

extension SelectionBootstrapperClient {
    static let unimplemented = Self(
        bootstrapSelectionsIfNeeded: {
            XCTFail("SelectionBootstrapperClient.bootstrapSelectionsIfNeeded is unimplemented")
        }
    )
}

private enum SelectionBootstrapperClientKey: DependencyKey {
    static let liveValue = SelectionBootstrapperClient.unimplemented
}

extension DependencyValues {
    var selectionBootstrapper: SelectionBootstrapperClient {
        get { self[SelectionBootstrapperClientKey.self] }
        set { self[SelectionBootstrapperClientKey.self] = newValue }
    }
}
