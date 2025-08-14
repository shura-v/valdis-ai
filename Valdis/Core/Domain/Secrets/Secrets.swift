//
//  Secrets.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


struct Secrets: Sequence {
    private var storage: [SecretKind: Secret] = [:]

    mutating func clear() {
        storage.removeAll()
    }
    
    mutating func set(_ secret: Secret) {
        storage[secret.kind] = secret
    }
    
    mutating func remove(_ kind: SecretKind) {
        storage.removeValue(forKey: kind)
    }

    subscript(kind: SecretKind) -> Secret? {
        return storage[kind]
    }
    
    func makeIterator() -> Dictionary<SecretKind, Secret>.Iterator {
        return storage.makeIterator()
    }
}
