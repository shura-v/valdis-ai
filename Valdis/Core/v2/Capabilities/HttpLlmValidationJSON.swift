import AnyLanguageModel
import Foundation
import JavaScriptCore

/// Read-only view for inspecting a response before the original bytes reach the SDK.
struct HttpLlmValidationJSON {
    typealias Value = AnyLanguageModel.JSONValue
    let object: [String: Value]
    private let numbers: [Substring]

    static func hasValidSyntax(_ text: String, context: JSContext? = JSContext()) -> Bool {
        guard let context else { return false }
        let string = JSStringCreateWithCFString(text as CFString)
        defer { JSStringRelease(string) }
        return JSValueMakeFromJSONString(context.jsGlobalContextRef, string) != nil
    }

    init(_ text: String, context: JSContext, invalid: AppErrorCode) throws {
        guard Self.hasValidSyntax(text, context: context) else { throw AppError(code: invalid) }

        // JSONDecoder doesn't expose number lexemes. Index them in the validation copy only;
        // quoted strings (including escapes) must pass through untouched.
        var literals: [Substring] = []
        let tokens = #/"(?:[^"\\]++|\\.)*"|-?[0-9][0-9.eE+\-]*/#.matchingSemantics(.unicodeScalar)
        let indexed = text.replacing(tokens) { token in
            let literal = token.output
            if literal.utf8.first == UInt8(ascii: "\"") { return String(literal) }
            literals.append(literal)
            return String(literals.count - 1)
        }
        guard let object = try? JSONDecoder().decode([String: Value].self, from: Data(indexed.utf8)) else {
            throw AppError(code: invalid)
        }
        self.object = object
        numbers = literals
    }

    func checkToolNumbers(in values: some Sequence<Value>) throws {
        for value in values {
            switch value {
            case let .int(index):
                guard Self.roundTrips(numbers[index]) else { throw AppError(code: .inference(.toolExecutionInvalidInput)) }
            case let .array(items): try checkToolNumbers(in: items)
            case let .object(fields): try checkToolNumbers(in: fields.values)
            default: break
            }
        }
    }

    private static func roundTrips(_ literal: Substring) -> Bool {
        guard let number = Double(literal), number.isFinite else { return false }
        let encoded: String
        if number == number.rounded() {
            // Valdis encodes whole tool numbers as Int; GeneratedContent stores them as Double.
            guard let integer = Int(exactly: number) else { return false }
            encoded = String(integer)
        } else {
            encoded = String(number)
        }
        guard literal != encoded else { return true }
        guard let source = decimalParts(literal), let result = decimalParts(encoded[...]) else { return false }
        return source == result
    }

    /// Compare decimal values without rounding through a fixed-precision Decimal or Double.
    private static func decimalParts(_ literal: Substring) -> (Bool, Substring, Int)? {
        let unsigned = literal.drop(while: { $0 == "-" })
        let parts = unsigned.split(maxSplits: 1, whereSeparator: { $0 == "e" || $0 == "E" })
        let mantissa = parts[0]
        let digits = mantissa.filter { $0 != "." }.drop(while: { $0 == "0" })
        guard !digits.isEmpty else { return (false, "0", 0) }
        let significant = digits.prefix(through: digits.lastIndex(where: { $0 != "0" })!)
        let fraction = mantissa.firstIndex(of: ".").map { mantissa.distance(from: $0, to: mantissa.endIndex) - 1 } ?? 0
        guard let exponent = parts.count == 2 ? Int(parts[1]) : 0 else { return nil }
        let scale = exponent.addingReportingOverflow(digits.count - significant.count - fraction)
        return scale.overflow ? nil : (literal.first == "-", significant, scale.partialValue)
    }
}
