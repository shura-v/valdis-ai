import Foundation
import MCP

/// Whether a discovered MCP tool is offered to the model.
enum MCPToolAvailability: Equatable, Sendable {
    case advertised
    /// `<serverName>__<toolName>` does not match `^[A-Za-z0-9_-]{1,64}$`.
    case invalidName
    /// A local tool or an earlier MCP tool already uses the same model tool name.
    case nameConflict
}

/// A tool discovered by a ready source, with the name the model sees.
struct MCPToolEntry: Equatable, Sendable {
    let serverName: String
    let tool: Tool
    let advertisedName: String
    let availability: MCPToolAvailability

    var definition: ToolDefinitionDTO {
        ToolDefinitionDTO(
            id: advertisedName,
            name: advertisedName,
            display_name: tool.title ?? tool.name,
            description: tool.description ?? "",
            input_schema: JSONValue(mcpValue: tool.inputSchema),
            enabled: true
        )
    }
}

extension MCPToolCatalogSnapshot {
    /// Tools of every ready source in row order; the first valid tool to claim a name keeps it.
    var toolEntries: [MCPToolEntry] {
        var claimedNames = Set(ClientToolRegistry.allNames)
        var entries: [MCPToolEntry] = []
        for row in rows {
            guard case let .ready(tools, _) = row.state else { continue }
            for tool in tools {
                let advertisedName = "\(row.serverName)__\(tool.name)"
                let availability: MCPToolAvailability
                if Self.isValidModelToolName(advertisedName) == false {
                    availability = .invalidName
                } else if claimedNames.insert(advertisedName).inserted {
                    availability = .advertised
                } else {
                    availability = .nameConflict
                }
                entries.append(
                    MCPToolEntry(
                        serverName: row.serverName,
                        tool: tool,
                        advertisedName: advertisedName,
                        availability: availability
                    )
                )
            }
        }
        return entries
    }

    var advertisedTools: [ToolDefinitionDTO] {
        toolEntries
            .filter { $0.availability == .advertised }
            .map(\.definition)
    }

    private static func isValidModelToolName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"),
                 UInt8(ascii: "-"):
                true
            default:
                false
            }
        }
    }
}

extension JSONValue {
    init(mcpValue value: Value) {
        switch value {
        case .null:
            self = .null
        case let .bool(bool):
            self = .bool(bool)
        case let .int(int):
            self = .number(Double(int))
        case let .double(double):
            self = .number(double)
        case let .string(string):
            self = .string(string)
        case let .data(mimeType, data):
            self = .string(data.dataURLEncoded(mimeType: mimeType))
        case let .array(values):
            self = .array(values.map(JSONValue.init(mcpValue:)))
        case let .object(values):
            self = .object(values.mapValues(JSONValue.init(mcpValue:)))
        }
    }
}
