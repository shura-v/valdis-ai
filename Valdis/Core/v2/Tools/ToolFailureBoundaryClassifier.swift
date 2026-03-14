import Foundation

enum ToolFailureBoundaryClassifier {
    static func normalize(
        outcome: ToolExecutionOutcome,
        request: ToolExecutionRequest
    ) -> ToolExecutionOutcome {
        switch outcome {
        case .success, .recoverable:
            return outcome
        case let .failure(appError):
            return classify(
                request: request,
                appError: appError
            )
        }
    }

    static func classify(
        request: ToolExecutionRequest,
        appError: AppError
    ) -> ToolExecutionOutcome {
        switch request.toolName {
        case NearbyPlacesTool.name:
            NearbyPlacesTool.classifyFailure(
                request: request,
                appError: appError
            )
        case CurrentDateTimeTool.name:
            CurrentDateTimeTool.classifyFailure(
                request: request,
                appError: appError
            )
        default:
            .failure(appError)
        }
    }
}
