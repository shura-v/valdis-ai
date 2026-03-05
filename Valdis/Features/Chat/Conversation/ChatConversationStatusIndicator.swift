import SwiftUI

struct ChatConversationStatusIndicator: View {
    let conversationState: ConversationState
    let isAwaitingResponse: Bool
    let historyPhase: ChatConversationFeature.State.HistoryPhase
    let isSessionConnected: Bool
    let canRetry: Bool
    let onRetry: () -> Void
    let errorMessage: String?
    @State private var isRetryVisible = false
    @State private var retryVisibilityTask: Task<Void, Never>?

    var isEmpty: Bool {
        conversationState == .idle
            && !isAwaitingResponse
            && historyPhase != .syncing
            && (errorMessage?.isEmpty == true || errorMessage == nil)
    }

    var body: some View {
        Group {
            switch conversationState {
            case .idle:
                if isAwaitingResponse {
                    indicatorRow(
                        text: isSessionConnected ? "Sending…" : "Reconnecting…",
                        color: .secondary,
                        showsSpinner: true
                    )
                } else if historyPhase == .syncing {
                    indicatorRow(
                        text: "Syncing…",
                        color: .secondary,
                        showsSpinner: true
                    )
                } else if let errorMessage, errorMessage.isEmpty == false {
                    indicatorRow(
                        text: errorMessage,
                        color: .red,
                        showsSpinner: false,
                        retryAction: canRetry ? onRetry : nil
                    )
                } else if isRetryVisible {
                    retryButton()
                } else {
                    EmptyView()
                }
            case .streaming:
                indicatorRow(
                    text: "\(AppEnvironment.shared.appName) is thinking...",
                    color: .secondary,
                    showsSpinner: true
                )
            case .error(let error):
                indicatorRow(
                    text: resolvedErrorMessage(error),
                    color: .red,
                    showsSpinner: false,
                    retryAction: canRetry ? onRetry : nil
                )
            }
        }
        .onAppear {
            refreshRetryVisibility()
        }
        .onChange(of: retryEligibility) { _, _ in
            refreshRetryVisibility()
        }
        .onDisappear {
            retryVisibilityTask?.cancel()
            retryVisibilityTask = nil
        }
    }

    @ViewBuilder
    private func indicatorRow(
        text: String,
        color: Color,
        showsSpinner: Bool,
        retryAction: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 8) {
            if showsSpinner {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            }

            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(color)
                .textSelection(.enabled)

            if let retryAction {
                Button(action: retryAction) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .resizable()
                        .frame(width: 20, height: 20)
                        .foregroundStyle(color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retry inference")
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, isEmpty ? 0 : 4)
    }

    private func retryButton() -> some View {
        Button(action: onRetry) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .resizable()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.secondary)
                Text("Looks like I got interrupted. Retry?")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resolvedErrorMessage(_ error: ConversationErrorType) -> String {
        if let message = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
            message.isEmpty == false
        {
            return message
        }
        switch error {
        case .unfinishedResponse:
            return "Unfinished response"
        case .cancelled:
            return "Response was cancelled"
        case .unsupportedLanguage:
            return "Unsupported language."
        case .capabilityUnavailable:
            return "Capability unavailable."
        case .guardrailViolation:
            return "Response blocked by guardrails."
        case .rateLimited:
            return "Too many requests. Try again."
        case .concurrentRequests:
            return "Another request is in progress."
        case .assetsUnavailable:
            return "Required assets are unavailable."
        case .decodingFailure:
            return "Failed to decode response."
        case .refusal:
            return "The model refused to answer."
        case .unsupportedGuide:
            return "Unsupported guide."
        case .failed:
            return "Something went wrong."
        }
    }

    private var retryEligibility: Bool {
        guard conversationState == .idle else { return false }
        guard isAwaitingResponse == false else { return false }
        guard historyPhase != .syncing else { return false }
        if let errorMessage, errorMessage.isEmpty == false {
            return false
        }
        return canRetry
    }

    private func refreshRetryVisibility() {
        retryVisibilityTask?.cancel()
        retryVisibilityTask = nil

        guard retryEligibility else {
            withAnimation(.easeOut(duration: 0.12)) {
                isRetryVisible = false
            }
            return
        }

        retryVisibilityTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard Task.isCancelled == false else { return }
            withAnimation(.easeIn(duration: 0.18)) {
                isRetryVisible = true
            }
        }
    }
}
