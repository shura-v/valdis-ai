//
//  String+empty.swift
//  Valdis
//
//  Created by super on 18.10.2025.
//

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonBlank: String? { trimmed.isEmpty ? nil : trimmed }
}

extension Optional where Wrapped == String {
    var nonEmpty: String? { self?.nonEmpty }
    var nonBlank: String? { self?.nonBlank }
}
