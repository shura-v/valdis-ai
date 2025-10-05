//
//  URL+Normalize.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation

extension String {
    public func normalizedURL(defaultScheme: String = "http") -> String {
        var urlString = self.trimmingCharacters(in: .whitespacesAndNewlines)

        // Add default scheme if missing
        if !urlString.contains("://") {
            if urlString.hasPrefix(":") || urlString.hasPrefix("/") {
                urlString = "\(defaultScheme)://localhost\(urlString)"
            } else {
                urlString = "\(defaultScheme)://\(urlString)"
            }
        }

        guard var comp = URLComponents(string: urlString) else {
            return self
        }

        // If host is empty, set it to localhost
        if (comp.host == nil || comp.host == "") && comp.scheme != nil {
            comp.host = "localhost"
        }

        // Collapse duplicate slashes in path
        if let path = comp.path.removingPercentEncoding {
            let parts = path.split(separator: "/").filter { !$0.isEmpty }
            comp.path = "/" + parts.joined(separator: "/")
            if path.hasSuffix("/") {
                comp.path += "/"
            }
        }

        // Remove trailing slash for root path: "/" → ""
        if comp.path == "/" { comp.path = "" }

        return comp.string ?? self
    }
}
