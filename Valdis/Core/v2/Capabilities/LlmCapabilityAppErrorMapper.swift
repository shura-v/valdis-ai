import Foundation

enum LlmCapabilityAppErrorMapper {
    static func appError(from error: Error) -> AppError? {
        switch error {
        case let appError as AppError:
            return appError

        case let providerToolCallError as ProviderToolCallParseError:
            return providerToolCallError.appError

        case AttachmentBinaryResolverError.attachmentsRootUnavailable:
            return AppError(
                code: .attachment(.missingImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "attachments_root_unavailable"
                ]),
                underlying: nil
            )

        case let AttachmentBinaryResolverError.attachmentNotFound(attachmentID):
            return AppError(
                code: .attachment(.missingImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "attachment_not_found",
                    "attachment_id": attachmentID.uuidString
                ]),
                underlying: nil
            )

        case let AttachmentBinaryResolverError.emptyOriginalPath(attachmentID):
            return AppError(
                code: .attachment(.missingImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "empty_original_path",
                    "attachment_id": attachmentID.uuidString
                ]),
                underlying: nil
            )

        case let AttachmentBinaryResolverError.unreadableFile(id, fileURL):
            return AppError(
                code: .attachment(.unreadableImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "unreadable_file",
                    "attachment_id": id.uuidString,
                    "file_url": fileURL.path
                ]),
                underlying: nil
            )

        case let AttachmentPayloadEncodingError.imageDecodeFailed(attachmentID):
            return AppError(
                code: .attachment(.corruptImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "decode_failed",
                    "attachment_id": attachmentID.uuidString
                ]),
                underlying: nil
            )

        case let AttachmentPayloadEncodingError.imageNormalizeFailed(attachmentID):
            return AppError(
                code: .attachment(.corruptImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "normalize_failed",
                    "attachment_id": attachmentID.uuidString
                ]),
                underlying: nil
            )

        case let AttachmentPayloadEncodingError.imageEncodeFailed(attachmentID):
            return AppError(
                code: .attachment(.corruptImageInput),
                context: nil,
                details: AppErrorDetails([
                    "image_input_failure": "encode_failed",
                    "attachment_id": attachmentID.uuidString
                ]),
                underlying: nil
            )

        default:
            return nil
        }
    }

    static func realtimePayload(
        for error: Error,
        fallbackDetails: [String: String]
    ) -> RealtimeErrorPayload {
        guard let appError = appError(from: error) else {
            return RealtimeErrorPayload(message: error.localizedDescription, details: fallbackDetails)
        }

        var details = fallbackDetails
        details["app_error_code"] = appError.code.stableCode
        if let context = appError.context {
            details["app_error_context"] = context.rawValue
        }
        if let appErrorDetails = appError.details {
            for entry in appErrorDetails.entries {
                details[entry.key] = entry.value
            }
        }

        return RealtimeErrorPayload(message: appError.userFacingMessage, details: details)
    }
}
