import AnyLanguageModel
import Foundation
import JavaScriptCore

enum HttpLlmResponseValidation {
    static func validate(in data: Data, apiType: LlmAPIType) throws {
        guard let text = String(data: data, encoding: .utf8), let context = JSContext() else {
            throw AppError(code: .inference(.decodingFailure))
        }
        let document = try HttpLlmValidationJSON(text, context: context, invalid: .inference(.decodingFailure))
        let root = document.object
        func check(_ arguments: AnyLanguageModel.JSONValue?, allowObject: Bool) throws {
            if allowObject, case let .object(object)? = arguments {
                try document.checkToolNumbers(in: object.values)
                return
            }
            guard let text = arguments?.stringValue else { throw AppError(code: .inference(.toolExecutionInvalidInput)) }
            let input = try HttpLlmValidationJSON(text, context: context, invalid: .inference(.toolExecutionInvalidInput))
            try input.checkToolNumbers(in: input.object.values)
        }

        // Validate the terminal round itself: SDK final.content also includes earlier tool-round text.
        func hasText(_ value: AnyLanguageModel.JSONValue?) -> Bool {
            value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        var callIDs = Set<String>()
        func checkCall(id: AnyLanguageModel.JSONValue?, name: AnyLanguageModel.JSONValue?) throws {
            guard let id = id?.stringValue, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  hasText(name), callIDs.insert(id).inserted else { throw AppError(code: .provider(.invalidResponse)) }
        }
        var hasAnswer = false, hasReasoning = false
        guard root["error"] == nil || root["error"] == .null else { throw AppError(code: .provider(.invalidResponse)) }
        switch apiType {
        case .completions:
            let choice = root["choices"]?.arrayValue?.first?.objectValue
            guard choice?["finish_reason"]?.stringValue?.lowercased() != "error",
                  let message = choice?["message"]?.objectValue else { throw AppError(code: .provider(.invalidResponse)) }
            hasAnswer = hasText(message["content"]) || hasText(message["refusal"])
            hasReasoning = hasText(message["reasoning"]) || hasText(message["reasoning_content"]) || message["reasoning_details"]?.arrayValue?.isEmpty == false
            let toolCalls = message["tool_calls"]?.arrayValue ?? []
            if choice?["finish_reason"] == .string("tool_calls"), toolCalls.isEmpty {
                throw AppError(code: .provider(.invalidResponse), details: .init(["finish_reason": "tool_calls"]))
            }
            if choice?["finish_reason"] == .string("length"), !toolCalls.isEmpty {
                throw AppError(code: .provider(.invalidResponse), details: .init(["finish_reason": "length"]))
            }
            for call in toolCalls {
                let function = call.objectValue?["function"]?.objectValue
                try checkCall(id: call.objectValue?["id"], name: function?["name"])
                try check(function?["arguments"], allowObject: false)
            }
        case .responses:
            if let status = root["status"], status != .string("completed") {
                throw AppError(code: .provider(.invalidResponse), details: .init(["response_status": status.stringValue ?? "invalid"]))
            }
            hasAnswer = hasText(root["output_text"])
            for item in root["output"]?.arrayValue ?? [] {
                guard let block = item.objectValue else { continue }
                switch block["type"]?.stringValue {
                case "reasoning": hasReasoning = true
                case "function_call":
                    try checkCall(id: block["call_id"], name: block["name"])
                    try check(block["arguments"], allowObject: true)
                case "message":
                    for part in block["content"]?.arrayValue ?? [] {
                        guard let call = part.objectValue, let type = call["type"]?.stringValue else { continue }
                        if type == "output_text", root["output_text"]?.stringValue == nil, hasText(call["text"]) { hasAnswer = true }
                        guard type == "tool_call" || type == "tool_use" else { continue }
                        try checkCall(id: call["id"], name: call["name"])
                        try check(call["arguments"] ?? call["input"], allowObject: true)
                    }
                default: continue
                }
            }
        case .anthropic:
            for item in root["content"]?.arrayValue ?? [] {
                let block = item.objectValue
                switch block?["type"]?.stringValue {
                case "tool_use":
                    guard root["stop_reason"] != .string("max_tokens") else {
                        throw AppError(code: .provider(.invalidResponse), details: .init(["stop_reason": "max_tokens"]))
                    }
                    try checkCall(id: block?["id"], name: block?["name"])
                    guard let input = block?["input"]?.objectValue else { throw AppError(code: .inference(.toolExecutionInvalidInput)) }
                    try document.checkToolNumbers(in: input.values)
                case "thinking", "redacted_thinking": hasReasoning = true
                case "text" where hasText(block?["text"]): hasAnswer = true
                default: continue
                }
            }
            if root["stop_reason"] == .string("tool_use"), callIDs.isEmpty {
                throw AppError(code: .provider(.invalidResponse), details: .init(["stop_reason": "tool_use"]))
            }
        }
        guard !callIDs.isEmpty || hasAnswer else {
            throw AppError(code: hasReasoning ? .provider(.thinkingWithoutFinalAnswer) : .provider(.emptyAssistantContent))
        }
    }
}
