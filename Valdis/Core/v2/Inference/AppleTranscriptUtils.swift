import Foundation
import FoundationModels

@available(iOS 26, macOS 26, *)
struct AppleTranscriptUtils {
    struct ParsedTranscript {
        var instructions: [String]
        var history: [PromptChunk]
    }

    func extract(
        transcript: Transcript,
        dropLastUser: Bool
    ) -> ParsedTranscript {
        var instructions: [String] = []
        var history: [PromptChunk] = []

        for entry in transcript {
            switch entry {
            case .instructions(let instructionsEntry):
                let text = segmentsText(instructionsEntry.segments)
                instructions.append(text)
            case .prompt(let prompt):
                let text = segmentsText(prompt.segments)
                history.append(PromptChunk(role: .user, content: text))
            case .response(let response):
                let text = segmentsText(response.segments)
                history.append(PromptChunk(role: .assistant, content: text))
            case .toolCalls, .toolOutput:
                continue
            @unknown default:
                continue
            }
        }

        if dropLastUser, let lastUserIndex = history.lastIndex(where: { $0.role == .user }) {
            history.remove(at: lastUserIndex)
        }

        return ParsedTranscript(
            instructions: instructions,
            history: history
        )
    }

    func segmentsText(_ segments: [Transcript.Segment]) -> String {
        let pieces = segments.compactMap { segment in
            switch segment {
            case .text(let textSegment):
                return textSegment.content
            case .structure(let structuredSegment):
                return ToolExecutionOutputEncoder.canonicalize(
                    jsonString: structuredSegment.content.jsonString
                )
            default:
                return nil
            }
        }
        return pieces.joined(separator: "\n")
    }

    func toolCalls(from transcript: Transcript) throws -> [ProviderToolCallPayload] {
        var parsed: [ProviderToolCallPayload] = []

        for entry in transcript {
            guard case let .toolCalls(toolCalls) = entry else {
                continue
            }

            for toolCall in toolCalls {
                parsed.append(
                    ProviderToolCallPayload(
                        id: toolCall.id,
                        toolName: toolCall.toolName,
                        arguments: try ProviderToolCallParser.decodeArguments(
                            toolCall.arguments.jsonString,
                            provider: "apple_foundation_models",
                            toolName: toolCall.toolName,
                            toolCallID: toolCall.id
                        )
                    )
                )
            }
        }

        return parsed
    }

    func latestUnresolvedToolCalls(from transcript: Transcript) throws -> [ProviderToolCallPayload] {
        var trailingOutputs: Set<String> = []

        for entry in transcript.reversed() {
            switch entry {
            case let .toolOutput(toolOutput):
                trailingOutputs.insert(toolOutput.id)

            case let .toolCalls(toolCalls):
                let unresolved = try toolCalls.compactMap { toolCall -> ProviderToolCallPayload? in
                    guard trailingOutputs.contains(toolCall.id) == false else {
                        return nil
                    }
                    return ProviderToolCallPayload(
                        id: toolCall.id,
                        toolName: toolCall.toolName,
                        arguments: try ProviderToolCallParser.decodeArguments(
                            toolCall.arguments.jsonString,
                            provider: "apple_foundation_models",
                            toolName: toolCall.toolName,
                            toolCallID: toolCall.id
                        )
                    )
                }
                return unresolved

            case .instructions, .prompt, .response:
                if trailingOutputs.isEmpty == false {
                    continue
                }
                return []

            @unknown default:
                return []
            }
        }

        return []
    }

    func toolOutputs(from transcript: Transcript) -> [ProviderToolOutputPayload] {
        transcript.compactMap { entry in
            guard case let .toolOutput(toolOutput) = entry else {
                return nil
            }

            return ProviderToolOutputPayload(
                id: toolOutput.id,
                toolName: toolOutput.toolName,
                content: segmentsText(toolOutput.segments)
            )
        }
    }

    func toolOutputEntry(
        for toolCall: ProviderToolCallPayload,
        result: ToolExecutionResult
    ) throws -> Transcript.Entry {
        .toolOutput(
            Transcript.ToolOutput(
                id: toolCall.id,
                toolName: toolCall.toolName,
                segments: [
                    .structure(
                        Transcript.StructuredSegment(
                            source: toolCall.toolName,
                            content: try ToolExecutionOutputEncoder.generatedContent(from: result.output)
                        )
                    )
                ]
            )
        )
    }

    func transcript(
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        dropLastHistoryEntry: Bool,
        tools: [ToolDefinitionDTO] = []
    ) -> Transcript? {
        let historyEntries = makeHistoryEntries(
            from: history,
            dropLast: dropLastHistoryEntry
        )
        let instructionEntries = systemPrompts.compactMap { prompt in
            makeEntry(role: "instructions", text: prompt.content, includeOptions: false)
        }
        let shouldAddEmptyInstructionsEntry = instructionEntries.isEmpty && tools.contains(where: \.enabled)
        let entries = (shouldAddEmptyInstructionsEntry
            ? [makeEntry(role: "instructions", text: "", includeOptions: false)]
            : instructionEntries) + historyEntries
        let json: [String: Any] = [
            "version": 1,
            "type": "FoundationModels.Transcript",
            "transcript": [
                "entries": entries
            ]
        ]
        guard JSONSerialization.isValidJSONObject(json) else {
            return nil
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: json)
            var transcript = try JSONDecoder().decode(Transcript.self, from: data)
            let toolDefinitions = try makeToolDefinitions(from: tools)
            if toolDefinitions.isEmpty == false {
                for index in transcript.indices {
                    guard case let .instructions(entry) = transcript[index] else {
                        continue
                    }
                    transcript[index] = .instructions(
                        Transcript.Instructions(
                            id: entry.id,
                            segments: entry.segments,
                            toolDefinitions: toolDefinitions
                        )
                    )
                }
            }
            return transcript
        } catch {
            return nil
        }
    }

    func makeHistoryEntries(
        from history: [PromptChunk],
        dropLast: Bool
    ) -> [[String: Any]] {
        let shouldDropLast = dropLast && history.last?.content == SummarizerPrompt.text
        let filteredHistory: ArraySlice<PromptChunk> = shouldDropLast ? history.dropLast() : history[...]
        return filteredHistory.compactMap { chunk in
            switch chunk.role {
            case .user:
                return makeEntry(role: "user", text: chunk.content, includeOptions: true)
            case .assistant:
                return makeEntry(role: "response", text: chunk.content, includeOptions: false)
            case .system:
                return nil
            }
        }
    }

    func makeEntry(
        role: String,
        text: String,
        includeOptions: Bool
    ) -> [String: Any] {
        var entry: [String: Any] = [
            "role": role,
            "id": UUID().uuidString,
            "contents": [
                [
                    "id": UUID().uuidString,
                    "type": "text",
                    "text": text
                ]
            ]
        ]
        if includeOptions {
            entry["options"] = [String: Any]()
        }
        return entry
    }

    func makeToolDefinitions(from tools: [ToolDefinitionDTO]) throws -> [Transcript.ToolDefinition] {
        try tools
            .filter(\.enabled)
            .map(makeToolDefinition(from:))
    }

    func makeToolDefinition(from tool: ToolDefinitionDTO) throws -> Transcript.ToolDefinition {
        let schema = try GenerationSchema(
            root: dynamicSchema(
                from: tool.input_schema,
                name: tool.name,
                fallbackDescription: tool.description
            ),
            dependencies: []
        )
        return Transcript.ToolDefinition(
            name: tool.name,
            description: tool.description,
            parameters: schema
        )
    }

    func dynamicSchema(
        from value: JSONValue,
        name: String,
        fallbackDescription: String? = nil
    ) -> DynamicGenerationSchema {
        switch value {
        case let .object(object):
            let description = object.stringValue(for: "description") ?? fallbackDescription

            if let anyOf = object.arrayValue(for: "anyOf") {
                return DynamicGenerationSchema(
                    name: name,
                    description: description,
                    anyOf: anyOf.enumerated().map { index, item in
                        dynamicSchema(
                            from: item,
                            name: "\(name)_choice_\(index)",
                            fallbackDescription: description
                        )
                    }
                )
            }

            let typeNames = object.typeNames
            if typeNames.contains("object") || object["properties"] != nil {
                let required = Set(object.stringArrayValue(for: "required") ?? [])
                let propertiesObject = object.objectValue(for: "properties") ?? [:]
                let properties: [DynamicGenerationSchema.Property] = propertiesObject.keys.sorted().map { key in
                    let property = propertiesObject[key] ?? .object([:])
                    return DynamicGenerationSchema.Property(
                        name: key,
                        description: property.objectDescription,
                        schema: dynamicSchema(from: property, name: key),
                        isOptional: required.contains(key) == false
                    )
                }
                return DynamicGenerationSchema(
                    name: name,
                    description: description,
                    properties: properties
                )
            }

            if typeNames.contains("array") {
                let itemValue = object["items"] ?? .object(["type": .string("string")])
                return DynamicGenerationSchema(
                    arrayOf: dynamicSchema(
                        from: itemValue,
                        name: "\(name)_item"
                    ),
                    minimumElements: object.intValue(for: "minItems"),
                    maximumElements: object.intValue(for: "maxItems")
                )
            }

            if typeNames.contains("string"),
               let choices = object.stringArrayValue(for: "enum") {
                return DynamicGenerationSchema(
                    name: name,
                    description: description,
                    anyOf: choices
                )
            }

            if typeNames.contains("integer") {
                return DynamicGenerationSchema(type: Int.self)
            }
            if typeNames.contains("number") {
                return DynamicGenerationSchema(type: Double.self)
            }
            if typeNames.contains("boolean") {
                return DynamicGenerationSchema(type: Bool.self)
            }
            return DynamicGenerationSchema(type: String.self)

        case .array:
            return DynamicGenerationSchema(
                arrayOf: DynamicGenerationSchema(type: String.self)
            )

        case .string:
            return DynamicGenerationSchema(type: String.self)
        case .number:
            return DynamicGenerationSchema(type: Double.self)
        case .bool:
            return DynamicGenerationSchema(type: Bool.self)
        case .null:
            return DynamicGenerationSchema(type: String.self)
        }
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    func stringValue(for key: String) -> String? {
        guard case let .string(value)? = self[key] else {
            return nil
        }
        return value
    }

    func arrayValue(for key: String) -> [JSONValue]? {
        guard case let .array(value)? = self[key] else {
            return nil
        }
        return value
    }

    func objectValue(for key: String) -> [String: JSONValue]? {
        guard case let .object(value)? = self[key] else {
            return nil
        }
        return value
    }

    func stringArrayValue(for key: String) -> [String]? {
        guard let values = arrayValue(for: key) else {
            return nil
        }
        return values.compactMap {
            guard case let .string(value) = $0 else {
                return nil
            }
            return value
        }
    }

    func intValue(for key: String) -> Int? {
        guard case let .number(value)? = self[key] else {
            return nil
        }
        return Int(exactly: value)
    }

    var typeNames: [String] {
        switch self["type"] {
        case let .string(value):
            return [value]
        case let .array(values):
            return values.compactMap {
                guard case let .string(value) = $0 else {
                    return nil
                }
                return value
            }
        default:
            return []
        }
    }
}

private extension JSONValue {
    var objectDescription: String? {
        guard case let .object(value) = self,
              case let .string(description)? = value["description"] else {
            return nil
        }
        return description
    }
}
