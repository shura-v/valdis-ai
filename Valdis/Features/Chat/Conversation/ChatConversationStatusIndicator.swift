import SwiftUI

struct ChatConversationStatusIndicator: View {
    var conversationId: UUID? = nil
    let conversationAppErrorCode: AppErrorCode?
    var presentedAppError: AppError? = nil
    var provider: ProviderSnapshot? = nil
    let conversationState: ConversationState
    let isAwaitingResponse: Bool
    let historyPhase: ChatConversationFeature.State.HistoryPhase
    let isSessionConnected: Bool
    let canRetry: Bool
    let onRetry: () -> Void
    let errorMessage: String?
    let activeToolDisplayNames: [String]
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
                        copyText: Self.copyableErrorText(
                            displayedText: errorMessage,
                            appError: effectiveAppError,
                            fallbackCode: conversationAppErrorCode,
                            conversationId: conversationId,
                            conversationState: conversationState,
                            provider: provider
                        ),
                        retryAction: canRetry ? onRetry : nil
                    )
                } else if isRetryVisible {
                    retryButton()
                } else {
                    EmptyView()
                        .padding(.bottom, -8)
                }
            case .streaming:
                indicatorRow(
                    text: "\(AppEnvironment.shared.appName) is thinking...",
                    secondaryText: usedToolsText(),
                    color: .secondary,
                    showsSpinner: true
                )
            case .error:
                let displayedError = resolvedErrorMessage(appErrorCode: conversationAppErrorCode)
                indicatorRow(
                    text: displayedError,
                    color: .red,
                    showsSpinner: false,
                    copyText: Self.copyableErrorText(
                        displayedText: displayedError,
                        appError: effectiveAppError,
                        fallbackCode: conversationAppErrorCode,
                        conversationId: conversationId,
                        conversationState: conversationState,
                        provider: provider
                    ),
                    retryAction: canRetry ? onRetry : nil
                )
            }
        }
        .padding(.bottom, 8)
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
        secondaryText: String? = nil,
        color: Color,
        showsSpinner: Bool,
        copyText: String? = nil,
        retryAction: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 8) {
            if showsSpinner {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: secondaryText == nil ? 0 : 2) {
                Text(text)
                    .font(.system(size: 15))
                    .foregroundStyle(color)
                    .textSelection(.enabled)
                if let secondaryText {
                    Text(secondaryText)
                        .font(.system(size: 13))
                        .foregroundStyle(color)
                        .textSelection(.enabled)
                }
            }

            if let copyText {
                CopyToClipboardButton(
                    text: copyText,
                    help: "Copy error",
                    buttonStyle: .plain
                )
                .foregroundStyle(color)
                .accessibilityLabel("Copy error")
            }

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

    static func copyableErrorText(
        displayedText: String,
        appError: AppError?,
        fallbackCode: AppErrorCode?,
        conversationId: UUID? = nil,
        conversationState: ConversationState? = nil,
        provider: ProviderSnapshot? = nil
    ) -> String {
        var lines = [displayedText]
        if let appError {
            lines.append("Code: \(appError.code.stableCode)")
            if let context = appError.context {
                lines.append("Context: \(context.rawValue)")
            }
            if let debugDetails = appError.debugDetails {
                lines.append("Details: \(debugDetails)")
            }
        } else if let fallbackCode {
            lines.append("Code: \(fallbackCode.stableCode)")
            lines.append("Source: stored_conversation_state")
        }
        if let provider {
            var parts = [provider.kind.rawValue]
            if let apiType = provider.apiType {
                parts.append(apiType.rawValue)
            }
            if let baseURL = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
                parts.append(baseURL)
            }
            lines.append("Provider: \(parts.joined(separator: " | "))")
        }
        if let conversationState {
            lines.append("State: \(conversationState)")
        }
        if let conversationId {
            lines.append("Conversation: \(conversationId.uuidString.lowercased())")
        }
        return lines.joined(separator: "\n")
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

    private var effectiveAppError: AppError? {
        presentedAppError ?? conversationId.flatMap(ConversationErrorDiagnostics.shared.error(for:))
    }

    private func resolvedErrorMessage(appErrorCode: AppErrorCode?) -> String {
        if let message = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
            message.isEmpty == false
        {
            return message
        }
        if let appErrorCode {
            return appErrorCode.summary
        }
        return "Something went wrong."
    }

    private func usedToolsText() -> String? {
        let names = activeToolDisplayNames.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        guard names.isEmpty == false else { return nil }
        return "Used tools: \(names.joined(separator: ", "))"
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
