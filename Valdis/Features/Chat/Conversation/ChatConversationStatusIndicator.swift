import SwiftUI

struct ChatConversationStatusIndicator: View {
    let conversationState: ConversationState
    let isAwaitingResponse: Bool
    let availableHeight: CGFloat
    let canRetry: Bool
    let onRetry: () -> Void
    let scrollToBottom: () -> Void
    let errorMessage: String?

    var body: some View {
        Group {
            switch conversationState {
            case .idle:
                if isAwaitingResponse {
                    indicatorRow(
                        text: "Sending…",
                        color: .secondary,
                        showsSpinner: true
                    )
                    .frame(minHeight: availableHeight - 100)
                    .transition(streamingTransition)
                } else if canRetry {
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
                .frame(minHeight: availableHeight - 100)
                .transition(streamingTransition)
                .onAppear {
                    scrollToBottom()
                }
            case .error(let error):
                indicatorRow(
                    text: resolvedErrorMessage(error),
                    color: .red,
                    showsSpinner: false,
                    retryAction: canRetry ? onRetry : nil
                )
        }
        }
    }

    private var streamingTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .bottom)),
            removal: .opacity.combined(with: .scale(scale: 0.8))
        )
    }

    @ViewBuilder
    private func indicatorRow(
        text: String,
        color: Color,
        showsSpinner: Bool,
        retryAction: (() -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if showsSpinner {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                }

                Text(text)
                    .font(.system(size: 15))
                    .foregroundStyle(color)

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
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func retryButton() -> some View {
        Button(action: onRetry) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .resizable()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.secondary)
                Text("Retry")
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
}
