import Foundation


enum OllamaVerifier {
    static func ping(urlString: String, bearer: String? = nil) async -> Bool {
        guard let url = URL(string: urlString + "/api/tags") else { return false }

        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        if let token = bearer, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            // Validate that this is Ollama tags JSON
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["models"] is [[String: Any]] {
                return true
            }
            return false
        } catch {
            return false
        }
    }
}
