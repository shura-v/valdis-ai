import AnyLanguageModel
import Foundation
import HTTPTypes

struct HttpLlmTransport: HTTPTransport {
    let apiType: LlmAPIType
    let apiKey: String
    let upstream: any HTTPTransport

    func send<Return>(
        request: HTTPRequest,
        body: Data?,
        timeout: Duration?,
        responseHandler: @concurrent (HTTPResponse, HTTPResponseBody) async throws -> Return
    ) async throws -> Return {
        try Task.checkCancellation()
        var request = request
        request.headerFields[.authorization] = nil
        request.headerFields[HTTPField.Name("x-api-key")!] = nil
        if apiKey.isEmpty == false {
            switch apiType {
            case .completions, .responses:
                request.headerFields[.authorization] = "Bearer \(apiKey)"
            case .anthropic:
                request.headerFields[HTTPField.Name("x-api-key")!] = apiKey
            }
        }
        return try await upstream.send(request: request, body: body, timeout: .seconds(600)) { response, body in
            try Task.checkCancellation()
            guard (200..<300).contains(response.status.code) else {
                let code: AppErrorCode
                switch response.status.code {
                case 401: code = .auth(.unauthorized)
                case 403: code = .auth(.forbidden)
                case 429: code = .inference(.rateLimited)
                default: code = .provider(.operationFailed)
                }
                throw AppError(code: code, details: .init(["http_status": String(response.status.code)]))
            }
            let contentType = response.headerFields[.contentType]?.lowercased() ?? ""
            guard contentType.hasPrefix("text/event-stream") == false else {
                throw AppError(code: .provider(.invalidResponse), details: .init(["content_type": contentType]))
            }
            guard request.method == .post else {
                return try await responseHandler(response, body)
            }
            let data = try await body.collect()
            try Task.checkCancellation()
            try HttpLlmResponseValidation.validate(in: data, apiType: apiType)
            let checkedBody = HTTPResponseBody(AsyncStream<Data> { continuation in
                continuation.yield(data)
                continuation.finish()
            })
            return try await responseHandler(response, checkedBody)
        }
    }
}
