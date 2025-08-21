import SwiftUI

struct SetupHealthCheckView: View {
    @EnvironmentObject private var healthCheck: SetupHealthCheck
    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var presenter: ContentPresenter

    
    @Environment(\.openWindow)   private var openWindow
    
    @State private var appeared = false
    @State private var visibleIndices: Set<Int> = []
    @State private var revealFinished = false

    private let stagger: UInt64 = 303_000_000
    private let postRevealPause: UInt64 = 303_000_000

    @State private var firedSuccess = false

    private let order: [Int] = [
        SetupStep.provider.rawValue,
        SetupStep.model.rawValue,
        SetupStep.stt.rawValue,
        SetupStep.tts.rawValue
    ]

    @State private var refreshTask: Task<Void, Never>? = nil
    @State private var revealTask: Task<Void, Never>? = nil

    var onSuccess: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            ForEach(order, id: \.self) { raw in
                if let step = SetupStep(rawValue: raw) {
                    let isVisible = visibleIndices.contains(raw)
                    SetupHealthRow(step: step)
                        .opacity(isVisible ? 1 : 0)
                        .offset(x: isVisible ? 0 : -16)
                }
            }
            if isInvalid {
                HStack(spacing: 12) {
                    Button("Open Settings") { openSettings() }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .onAppear {
            onAppearActions()
        }
        .onDisappear {
            cancelTasks()
        }
    }

    private func openSettings() {
        presenter.present(onDismiss: {
            displayProgress()
        }) {
            NavigationStack {
                SetupTabsView()
            }
        }
    }
    
    private func retryHealthCheck() {
        refreshTask?.cancel()
        refreshTask = Task {
            await healthCheck.refreshAll(using: selection)
        }
    }

    private func onAppearActions() {
        appeared = true
        displayProgress()
    }
    
    private func displayProgress() {
        revealFinished = false
        visibleIndices.removeAll()
        firedSuccess = false

        refreshTask?.cancel()
        refreshTask = Task {
            await healthCheck.refreshAll(using: selection)
        }

        revealTask?.cancel()
        revealTask = Task { [order] in
            for i in order.indices {
                try? await Task.sleep(nanoseconds: stagger)
                await MainActor.run {
                    _ = withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        visibleIndices.insert(order[i])
                    }
                }
            }
            // Small grace period to let the last row finish animating
            try? await Task.sleep(nanoseconds: postRevealPause)
            await MainActor.run {
                revealFinished = true
                maybeFireSuccess()
            }
        }
    }

    private func maybeFireSuccess() {
        guard !firedSuccess else { return }
        let allVisible = visibleIndices.count == order.count
        let allGood = healthCheck.invalidSteps.isEmpty
        if revealFinished && allVisible && allGood {
            firedSuccess = true
            onSuccess?()
        }
    }

    private var isInvalid: Bool {
        revealFinished && !healthCheck.invalidSteps.isEmpty
    }

    @MainActor
    private func cancelTasks() {
        refreshTask?.cancel(); refreshTask = nil
        revealTask?.cancel(); revealTask = nil
        revealFinished = false
    }
}

