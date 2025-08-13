//
//  ProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

import SwiftUI

struct ProviderSetupView: View {
    // Persist base URL in UserDefaults so it's shared across the app
    @AppStorage(DefaultsKey.endpointBaseURL) private var baseURL: String = Settings.endpointBaseURL
    // Bearer stays in-memory for now (we'll move to Keychain later)
    @State private var bearerToken: String = Settings.endpointBearer

    let onContinue: () -> Void

    init(onContinue: @escaping () -> Void) {
        self.onContinue = onContinue
    }

    @State private var isChecking = false
    @State private var status: Status = .none
    @State private var checkTask: Task<Void, Never>? = nil
    enum Status { case none, ok, fail }

    @MainActor private func setChecking(_ value: Bool) {
        isChecking = value
    }

    private func checkConnection(advanceOnSuccess: Bool = false) async {
        if isChecking { return }

        let candidate = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else {
            await MainActor.run { status = .none }
            return
        }

        await MainActor.run {
            isChecking = true
            status = .none
        }

        let ok = await OllamaVerifier.ping(
            urlString: candidate,
            bearer: bearerToken.isEmpty ? nil : bearerToken
        )

        await MainActor.run {
            isChecking = false
            status = ok ? .ok : .fail
            if ok && advanceOnSuccess { onContinue() }
        }
    }

    private func normalizedBaseURL() -> String {
        var urlString = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ensure scheme
        if !urlString.hasPrefix("http://") && !urlString.hasPrefix("https://") {
            urlString = "http://" + urlString
        }
        // Fix repeated slashes in path (except after scheme)
        if let urlComponents = URLComponents(string: urlString) {
            var path = urlComponents.path
            while path.contains("//") {
                path = path.replacingOccurrences(of: "//", with: "/")
            }
            var components = urlComponents
            components.path = path
            if let fixedURL = components.url {
                urlString = fixedURL.absoluteString
            }
        }
        return urlString
    }

    var body: some View {
        SetupStepView(
            onContinue: handleContinue
        ) {
            Form() {
                Section() {
                    HStack {
                        TextField("Ollama base URL", text: $baseURL)
                            .submitLabel(.go)
                            .onSubmit { handleContinue() }
                            .onChange(of: baseURL) {
                                checkTask?.cancel()
                                checkTask = Task {
                                    try? await Task.sleep(nanoseconds: 500_000_000)
                                    guard !Task.isCancelled else { return }
                                    await checkConnection()
                                }
                            }
                        
                        if baseURL != "http://localhost:11434" {
                            Button("Reset to default") { baseURL = "http://localhost:11434" }
                                .font(.caption)
                                .controlSize(.small)
                                .foregroundStyle(.secondary)
                        }
                    }
                    
                    SecureField("Bearer (optional)", text: $bearerToken)

                    Group {
                        if isChecking {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Let’s see if the beast is awake…").foregroundStyle(.secondary)
                            }
                        } else {
                            switch status {
                            case .ok:
                                Label("Llama is awake and ready 🦙✨", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            case .fail:
                                Label("No response from Ollama. Probably enjoying some fresh grass… 🦙🌱", systemImage: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                            case .none:
                                EmptyView()
                            }
                        }
                    }
                    .animation(.default, value: isChecking)
                    .animation(.default, value: status)
                }
                
                if status == .fail {
                    Section() {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Ollama is required for Valdis to work. Try running it, or download if you haven’t yet.")
                                .foregroundStyle(.secondary)
                            
                            Link("Download Ollama", destination: URL(string: "https://ollama.com/download")!)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #else
            .formStyle(.grouped)
            #endif
        }.task {
            await checkConnection()
        }
    }

    private func handleContinue() {
        baseURL = normalizedBaseURL()
        Task { await checkConnection(advanceOnSuccess: true) }
    }
}

#Preview { ProviderSetupView(onContinue: {}) }
