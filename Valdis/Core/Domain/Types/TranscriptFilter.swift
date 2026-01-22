import Foundation

struct TranscriptFilter {
    static func redactedText(_ text: String) -> String {
        var updated = text
        for expression in redactions {
            let range = NSRange(updated.startIndex..<updated.endIndex, in: updated)
            updated = expression.stringByReplacingMatches(in: updated, range: range, withTemplate: "")
        }
        return updated
    }

    static func shouldDrop(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return true }
        if containsLettersOrDigits(trimmed) == false {
            return true
        }
        if isBlacklisted(trimmed) {
            return true
        }
        if isShortServiceNote(trimmed) {
            return true
        }
        if isSingleWordParenthetical(trimmed) {
            return true
        }
        guard let body = removingTrailingEllipsis(from: trimmed) else {
            return false
        }
        return isSingleSentence(body)
    }

    private static let blacklist: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\bd\wm\w\s?(T|Т)\S*k\b"#, // DimaTorzok
            #"А\.Семкин"#,
            #"(?i)^\s*(thank\s*you[.,]*\s*)+\s*$"#,
            #"^.зв$"#,
            #"(?i)\bСпасибо за просмотр\b"#,
            #"^\*\S.{0,30}$"#,
            #"^\s*\(.*$"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let redactions: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\[\s*blank[ _]+audio\s*\]"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static func isBlacklisted(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return blacklist.contains { expression in
            expression.firstMatch(in: text, range: range) != nil
        }
    }

    private static func isShortServiceNote(_ text: String) -> Bool {
        if startsWithBracketedServiceNote(text) {
            return true
        }
        return startsWithHyphenNoSpace(text)
    }

    private static func startsWithBracketedServiceNote(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        guard first == "[" || first == "]" else { return false }
        return text.count < 32
    }

    private static func startsWithHyphenNoSpace(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard scalars.isEmpty == false else { return false }
        guard isHyphenLike(scalars.first) else { return false }
        guard scalars.count > 1 else { return true }
        let secondIndex = scalars.index(after: scalars.startIndex)
        let second = scalars[secondIndex]
        return second != " "
    }

    private static func isSingleWordParenthetical(_ text: String) -> Bool {
        guard text.first == "(", text.last == ")" else { return false }
        let innerStart = text.index(after: text.startIndex)
        let innerEnd = text.index(before: text.endIndex)
        let inner = text[innerStart..<innerEnd].trimmingCharacters(in: .whitespacesAndNewlines)
        guard inner.isEmpty == false else { return false }
        return inner.contains { $0.isWhitespace } == false
    }

    private static func containsLettersOrDigits(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    private static func isHyphenLike(_ scalar: UnicodeScalar?) -> Bool {
        guard let scalar else { return false }
        return scalar == "-" || scalar == "–" || scalar == "—"
    }

    private static func removingTrailingEllipsis(from text: String) -> String? {
        if text.hasSuffix("\u{2026}") {
            return String(text.dropLast())
        }
        if text.hasSuffix("...") {
            return String(text.dropLast(3))
        }
        return nil
    }

    private static func isSingleSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return true }
        return containsNonEllipsisSentenceTerminator(trimmed) == false
    }

    private static func containsNonEllipsisSentenceTerminator(_ text: String) -> Bool {
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "!" || character == "?" {
                return true
            }
            if character == "." {
                var dotCount = 1
                var nextIndex = index + 1
                while nextIndex < characters.count, characters[nextIndex] == "." {
                    dotCount += 1
                    nextIndex += 1
                }
                if dotCount == 1 {
                    return true
                }
                index = nextIndex
                continue
            }
            if character == "\u{2026}" {
                index += 1
                continue
            }
            index += 1
        }
        return false
    }
}
