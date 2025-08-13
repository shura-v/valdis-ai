//
//  OllamaClient.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation


protocol OllamaClient {
    func ping() async -> Bool
    func listModels() async throws -> [String]
}

final class DefaultOllamaClient: OllamaClient {
    let baseURL: String
    let bearer: String?

    static let defaultURL = "http://127.0.0.1:11434"

    init(baseURL: String, bearer: String?) {
        self.baseURL = baseURL
        self.bearer = (bearer?.isEmpty ?? true) ? nil : bearer
    }
    
    private func makeRequest(path: String) -> URLRequest? {
        guard let url = URL(string: baseURL + path) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        if let token = bearer, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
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
    
    func ping() async -> Bool {
        do { _ = try await listModels(); return true } catch { return false }
    }
}
