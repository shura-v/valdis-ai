import XCTest
@testable import Valdis

final class ToolDefinitionDTOTests: XCTestCase {
    func testDecodesMissingIsDeviceOnlyAsFalse() throws {
        let data = """
        {
          "id": "tool.current_date_time",
          "name": "current_date_time",
          "display_name": "Date and Time",
          "description": "Returns the current local date and time.",
          "input_schema": {
            "type": "object",
            "properties": {},
            "additionalProperties": false
          },
          "enabled": true,
          "execution_policy": {
            "timeout_seconds": 5
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ToolDefinitionDTO.self, from: data)

        XCTAssertFalse(decoded.is_device_only)
    }

    func testEncodesAndDecodesIsDeviceOnly() throws {
        let definition = ToolDefinitionDTO(
            id: "tool.current_date_time",
            name: "current_date_time",
            display_name: "Date and Time",
            description: "Returns the current local date and time.",
            input_schema: .object([
                "type": .string("object"),
                "properties": .object([:]),
                "additionalProperties": .bool(false)
            ]),
            enabled: true,
            is_device_only: true
        )

        let encoded = try JSONEncoder().encode(definition)
        let decoded = try JSONDecoder().decode(ToolDefinitionDTO.self, from: encoded)

        XCTAssertTrue(decoded.is_device_only)
    }

    func testCurrentDateTimeDefinitionIsMarkedDeviceOnly() {
        let definition = ClientToolRegistry.currentDateTime.definition(enabled: true)

        XCTAssertTrue(definition.is_device_only)
    }

    func testNearbyPlacesDefinitionIsMarkedDeviceOnly() {
        let definition = ClientToolRegistry.nearbyPlaces.definition(enabled: true)

        XCTAssertTrue(definition.is_device_only)
    }
}
