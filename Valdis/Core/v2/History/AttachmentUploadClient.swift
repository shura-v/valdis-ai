import Foundation

enum AttachmentUploadClientError: Error, Equatable, Sendable {
    case unsupportedProviderKind
    case invalidBaseURL(String)
    case uploadRequestFailed(statusCode: Int)
    case malformedResponse
    case acknowledgementMismatch(expected: UUID, actual: UUID)
}

struct AttachmentUploadClient: Sendable {
    var upload: @Sendable (
        _ provider: ProviderSnapshot,
        _ conversationID: UUID,
        _ attachment: ResolvedAttachmentBinary
    ) async throws -> UUID
}

extension AttachmentUploadClient {
    static let noop = Self { _, _, attachment in
        attachment.id
    }

    static func live(
        keychain: KeychainClient = .live,
        session: URLSession = .shared
    ) -> Self {
        Self { provider, conversationID, attachment in
            guard provider.connectionType == .serverBacked else {
                throw AttachmentUploadClientError.unsupportedProviderKind
            }
            guard let endpoint = ServerBackedEndpoint(rawValue: provider.baseURL),
                  let wsURL = endpoint.appendingRealtimePath("/api/v1/attachments/upload"),
                  var components = URLComponents(url: wsURL, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme?.lowercased()
            else {
                throw AttachmentUploadClientError.invalidBaseURL(provider.baseURL)
            }

            switch scheme {
            case "wss":
                components.scheme = "https"
            case "ws":
                components.scheme = "http"
            default:
                throw AttachmentUploadClientError.invalidBaseURL(provider.baseURL)
            }
            guard let uploadURL = components.url else {
                throw AttachmentUploadClientError.invalidBaseURL(provider.baseURL)
            }

            var request = URLRequest(url: uploadURL)
            request.httpMethod = "POST"

            let resolvedAuth = try provider.authCredentials.resolved(using: keychain)
            if let header = resolvedAuth.authorizationHeader {
                request.setValue(header.value, forHTTPHeaderField: header.name)
            }

            let boundary = "Boundary-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = multipartBody(
                conversationID: conversationID,
                attachment: attachment,
                boundary: boundary
            )

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AttachmentUploadClientError.malformedResponse
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AttachmentUploadClientError.uploadRequestFailed(statusCode: http.statusCode)
            }

            let decoded: AttachmentUploadAckPayload
            do {
                decoded = try JSONDecoder().decode(AttachmentUploadAckPayload.self, from: data)
            } catch {
                throw AttachmentUploadClientError.malformedResponse
            }

            guard decoded.attachment_id == attachment.id else {
                throw AttachmentUploadClientError.acknowledgementMismatch(
                    expected: attachment.id,
                    actual: decoded.attachment_id
                )
            }

            return decoded.attachment_id
        }
    }
}

private extension AttachmentUploadClient {
    static func multipartBody(
        conversationID: UUID,
        attachment: ResolvedAttachmentBinary,
        boundary: String
    ) -> Data {
        let mime = attachment.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        let contentType = mime.isEmpty ? "application/octet-stream" : mime
        let ext = fileExtension(for: contentType)
        let filename = ext.isEmpty
            ? attachment.id.uuidString.lowercased()
            : "\(attachment.id.uuidString.lowercased()).\(ext)"
        let boundaryPrefix = "--\(boundary)\r\n"
        var data = Data()

        appendUTF8(boundaryPrefix, to: &data)
        appendUTF8("Content-Disposition: form-data; name=\"conversation_id\"\r\n\r\n", to: &data)
        appendUTF8("\(conversationID.uuidString)\r\n", to: &data)

        appendUTF8(boundaryPrefix, to: &data)
        appendUTF8("Content-Disposition: form-data; name=\"attachment_id\"\r\n\r\n", to: &data)
        appendUTF8("\(attachment.id.uuidString)\r\n", to: &data)

        appendUTF8(boundaryPrefix, to: &data)
        appendUTF8("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n", to: &data)
        appendUTF8("Content-Type: \(contentType)\r\n\r\n", to: &data)
        data.append(attachment.bytes)
        appendUTF8("\r\n", to: &data)

        appendUTF8("--\(boundary)--\r\n", to: &data)
        return data
    }

    static func fileExtension(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/jpeg":
            "jpg"
        case "image/png":
            "png"
        case "image/webp":
            "webp"
        case "image/heic":
            "heic"
        default:
            ""
        }
    }

    static func appendUTF8(_ string: String, to data: inout Data) {
        if let value = string.data(using: .utf8) {
            data.append(value)
        }
    }
}
