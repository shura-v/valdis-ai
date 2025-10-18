//
//  ServerBackedProviderSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025.
//

import Foundation
import SwiftUI

struct ServerBackedProviderSetupView: View {
    enum RemoteStatus {
        case idle
        case checking
        case ok
        case fail
    }

    @Binding var isValid: Bool
    @EnvironmentObject private var deps: AppDependencies

    @State private var remoteHost: String = ""
    @State private var remotePort: String = ""
    @State private var remoteStatus: RemoteStatus = .idle
    @State private var remoteError: String?

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView(title: "Server-backed provider") {
            remoteForm
            footer
        }
        .onAppear(perform: bootstrap)
        .onChange(of: remoteStatus) { _, _ in
            refreshValidity()
        }
    }

    private var remoteForm: some View {
        Form {
            Section {
                TextField("Server host", text: $remoteHost)
                    .submitLabel(.next)
                    .disableAutocorrection(true)
                    #if os(iOS)
                        .autocapitalization(.none)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: remoteHost) { oldValue, newValue in
                        if sanitizeHost(oldValue) != sanitizeHost(newValue) {
                            resetRemoteStatus()
                        }
                    }

                TextField("Port", text: $remotePort)
                    .submitLabel(.done)
                    #if os(iOS)
                        .keyboardType(.numberPad)
                    #endif
                    .onChange(of: remotePort) { oldValue, newValue in
                        let filtered = newValue.filter { $0.isNumber }
                        if filtered != newValue {
                            remotePort = filtered
                        }
                        if filtered != oldValue.filter({ $0.isNumber }) {
                            resetRemoteStatus()
                        }
                    }

                HStack(spacing: 8) {
                    Group {
                        switch remoteStatus {
                        case .idle:
                            EmptyView()
                        case .checking:
                            ProgressView()
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                            Text("Checking if server is awake…")
                                .foregroundStyle(.secondary)
                        case .ok:
                            Label("Server is awake ✨", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .fail:
                            Label(remoteFailureMessage, systemImage: "xmark.octagon.fill")
                                .foregroundStyle(.red)
                                .contentTransition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: remoteStatus)

                    Spacer()

                    Button("Poke") {
                        Task { await checkRemoteServer() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(remoteStatus == .checking || sanitizedRemoteHost.isEmpty || remotePort.isEmpty)
                }
            }
        }
        .styledForm()
    }

    private var footer: some View {
        SetupFooterView {
            SetupFooterText("Keep \(AppEnvironment.shared.appName) running on a Mac and expose its Realtime server.\n" +
                            "Enter its IP or hostname and port, then tap “Poke”.")
        }
    }

    // MARK: - Lifecycle
    @MainActor
    private func bootstrap() {
        remoteHost = deps.settings.realtimeRemoteServerHost
        remotePort = String(deps.settings.realtimeRemoteServerPort)

        if !remoteHost.isEmpty {
            Task { await checkRemoteServer() }
        } else {
            refreshValidity()
        }
    }

    // MARK: - Validation helpers
    private var sanitizedRemoteHost: String {
        sanitizeHost(remoteHost)
    }

    private var remoteFailureMessage: String {
        if let remoteError, !remoteError.isEmpty {
            return "No response from server. \(remoteError)"
        }
        return "No response from server."
    }

    private var baseValidity: Bool {
        remoteStatus == .ok
    }

    private var hasPendingRemoteChanges: Bool {
        guard let port = Int(remotePort), (1...65535).contains(port) else { return true }
        let host = sanitizedRemoteHost
        return deps.settings.isUsingLocalRealtimeServer
            || deps.settings.realtimeRemoteServerHost != host
            || deps.settings.realtimeRemoteServerPort != port
    }

    @MainActor
    private func refreshValidity() {
        isValid = baseValidity && !hasPendingRemoteChanges
    }

    // MARK: - Actions
    @MainActor
    private func checkRemoteServer() async {
        remoteStatus = .checking
        remoteError = nil

        let host = sanitizedRemoteHost
        if remoteHost != host {
            remoteHost = host
        }

        guard !host.isEmpty else {
            remoteStatus = .fail
            remoteError = "Remote host is empty"
            refreshValidity()
            return
        }

        guard let port = Int(remotePort), (1...65535).contains(port) else {
            remoteStatus = .fail
            remoteError = "Port must be between 1 and 65535"
            refreshValidity()
            return
        }

        guard let url = RealtimeServerProbe.makeRealtimeURL(host: host, port: port) else {
            remoteStatus = .fail
            remoteError = "Endpoint is incomplete"
            refreshValidity()
            return
        }

        do {
            try await RealtimeServerProbe.ping(url: url)
            guard !Task.isCancelled else { return }
            remoteStatus = .ok
            remoteError = nil
            persistRemoteConfiguration(host: host, port: port)
            refreshValidity()
        } catch {
            remoteStatus = .fail
            remoteError = error.localizedDescription
            refreshValidity()
        }
    }

    @MainActor
    private func persistRemoteConfiguration(host: String, port: Int) {
        deps.settings.isUsingLocalRealtimeServer = false
        deps.settings.realtimeRemoteServerHost = host
        deps.settings.realtimeRemoteServerPort = port
    }

    @MainActor
    private func resetRemoteStatus() {
        remoteStatus = .idle
        remoteError = nil
        refreshValidity()
    }

    private func sanitizeHost(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
