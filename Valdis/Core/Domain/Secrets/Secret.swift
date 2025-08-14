//
//  Secret.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import SwiftData
import Foundation

/// Описывает секрет: его вид и значение.
struct Secret {
    let kind: SecretKind
    let value: Data?
    
    var stringValue: String? {
        guard let value else { return nil }
        return String(data: value, encoding: .utf8)
    }
}
