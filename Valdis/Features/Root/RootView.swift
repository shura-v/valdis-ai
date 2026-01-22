import ComposableArchitecture
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    #if os(iOS)
        @EnvironmentObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    #endif
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    private let mainStore: StoreOf<MainFeature>
    private let serverSetupStore: StoreOf<ServerSetupFeature>
    @ObservedObject private var alertStore: StoreOf<AlertFeature>
    #if os(macOS)
        @Environment(\.openSettings) private var openSettings
    #endif

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        mainStore: StoreOf<MainFeature>,
        serverSetupStore: StoreOf<ServerSetupFeature>,
        alertStore: StoreOf<AlertFeature>
    ) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.mainStore = mainStore
        self.serverSetupStore = serverSetupStore
        self._alertStore = ObservedObject(wrappedValue: alertStore)
    }

    var body: some View {
        Group {
            switch store.route {
            case .welcome:
                WelcomeView()
                    .hideTitlebar()
            case .setup:
                InitialSetupView(
                    appSettingsStore: appSettingsStore,
                    serverSetupStore: serverSetupStore
                )
                .hideTitlebar()
            case .main:
                MainView(store: mainStore)
            }
        }
        .overlay {
            AlertView(store: alertStore)
        }
        .id(store.route)
        .animation(.easeInOut, value: store.route)
        #if os(macOS)
            .onAppear {
                setupPresentation.registerOpenSettings { openSettings() }
            }
        #endif
        .task { await store.send(.observeSettings).finish() }
    }

    #if os(iOS)
        private func goNext() {
            guard initialSetupStore.currentIsValid else { return }
            if initialSetupStore.isLastStep {
                store.send(.completeInitialSetup)
            } else {
                initialSetupStore.send(.goNext)
            }
        }

        private func goPrev() {
            if initialSetupStore.isFirstStep {
                store.send(.showWelcome)
            } else {
                initialSetupStore.send(.goPrevious)
            }
        }
    #endif
}

extension View {

    fileprivate func hideTitlebar() -> some View {
        self
            #if os(macOS)
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            #endif
    }
}
