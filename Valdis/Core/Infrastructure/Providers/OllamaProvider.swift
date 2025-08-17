//
//  OllamaProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation

final class OllamaProvider: LLMProvider {
    let baseURL: String
    private let bearer: String?
    let secretRepo = SecretRepository.shared

    init(baseURL: String, keychainRef: String = "", credentials: String = "") throws {
        self.baseURL = baseURL
        if keychainRef.isEmpty {
            print("Using credentials directly")
            self.bearer = HTTPAuth.normalizeBearer(credentials)
        } else {
            print("Using keychain reference: \(keychainRef)")
            let token = try secretRepo.get(for: keychainRef)
            self.bearer = HTTPAuth.normalizeBearer(token ?? "")
        }
        print(self.bearer ?? "no bearer")
    }
    
    private func makeRequest(path: String) -> URLRequest? {
        guard let url = URL(string: path, relativeTo: URL(string: baseURL)) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let header = HTTPAuth.bearerHeader(from: bearer) {
            req.setValue(header.value, forHTTPHeaderField: header.field)
        }
        return req
    }
    
    struct TagsResponse: Decodable {
        struct Tag: Decodable { let name: String }
        let models: [Tag]
    }
    
    func listModels() async throws -> [String] {
        guard let req = makeRequest(path: "/api/tags") else { throw URLError(.badURL) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        return decoded.models.map { $0.name }.sorted()
    }
    
   
    func probeConnection() async throws {
        _ = try await listModels()
    }
}
