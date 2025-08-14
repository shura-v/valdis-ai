//
//  SecretRepository.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import Foundation

protocol SecretRepository {
    func namespacedKey(kind: SecretKind, for id: UUID?) -> String
    
    @discardableResult
    func setSecret(_ secret: Secret, for id: UUID?, synchronizable: Bool) throws -> Bool

    func getSecret(kind: SecretKind, for id: UUID?) throws -> Secret?

    @discardableResult
    func deleteSecret(kind: SecretKind, for id: UUID?) throws -> Bool
}
