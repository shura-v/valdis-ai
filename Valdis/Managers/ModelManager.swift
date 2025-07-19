//
//  ModelManager.swift
//  Varis
//
//  Created by Alexander Vlasov on 6. 7. 2025..
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class ModelManager: ObservableObject {
    @Published var sources: [ModelSource] = []
    @Published var selectedSource: ModelSource?
    @Published var selectedModel: String?
    @Published var errorMessage: String?

    @AppStorage("hasCompletedSetup") var hasCompletedSetup: Bool = false

    func addSource(url: String, alias: String) async {
        errorMessage = nil

        do {
            let models = try await fetchModels(from: url)

            let newSource = ModelSource(
                name: alias == "" ? url : alias,
                url: url,
                models: models,
                isAlive: true
            )

            if !sources.contains(where: { $0.url == url }) {
                sources.append(newSource)
                selectedSource = newSource
                selectedModel = models.first
            }
        } catch {
            errorMessage = "Error: \(error.localizedDescription)"
        }
    }

    func fetchModels(from urlString: String) async throws -> [String] {
        let cleanedUrlString =
            urlString.hasSuffix("/") ? String(urlString.dropLast()) : urlString
        guard let url = URL(string: "\(cleanedUrlString)/api/tags") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 3

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResp = response as? HTTPURLResponse,
            httpResp.statusCode == 200
        else {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(
            OllamaTagsResponse.self,
            from: data
        )
        return decoded.models.map { $0.name }
    }

    func renameSource(_ source: ModelSource, to newName: String) {
        if let index = sources.firstIndex(of: source) {
            sources[index].name = newName
        }
    }

    private struct OllamaTagsResponse: Decodable {
        struct Model: Decodable {
            let name: String
        }
        let models: [Model]
    }
}
