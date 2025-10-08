//
//  ServerSetupView.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import Foundation
import Observation
import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

private enum ServerDefaults {
    static let remoteHelpCommand = "tailscale serve --bg --https 13434 127.0.0.1:13434"
}

struct ServerSetupView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case local
        case remote

        var id: String { rawValue }
    }

    enum RemoteStatus {
        case idle
        case checking
        case ok
        case fail
    }

    @Binding var isValid: Bool
    @EnvironmentObject private var deps: AppDependencies

    @State private var mode: Mode = .local
    @State private var localPort: String = ""
    @State private var remoteHost: String = ""
    @State private var remotePort: String = ""
    @State private var remoteStatus: RemoteStatus = .idle
    @State private var remoteError: String?

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupContainerTitle("Realtime server")

            modePicker
                .padding(.horizontal)
                .padding(.top, 16)

            Group {
                switch mode {
                case .local:
                    localForm
                case .remote:
                    remoteForm
                }
            }
            .animation(.easeInOut(duration: 0.2), value: mode)

            Spacer()

            footer
        }
        .onAppear(perform: bootstrap)
    }

    private var modePicker: some View {
        Picker("Server mode", selection: $mode) {
            Text("On this device").tag(Mode.local)
            Text("Remote Mac").tag(Mode.remote)
        }
        .pickerStyle(.segmented)
        .onChange(of: mode) { _, newValue in
            apply(mode: newValue)
        }
    }

    private var localForm: some View {
        StyledForm {
            Section {
                TextField("Port", text: $localPort)
                    .submitLabel(.done)
                    #if os(iOS)
                        .keyboardType(.numberPad)
                    #endif
                    .onChange(of: localPort) { _, new in
                        localPort = new.filter { $0.isNumber }
                        if let port = validateLocalPort(from: localPort) {
                            deps.settings.realtimeLocalServerPort = port
                        }
                    }
                    .onSubmit {
                        applyLocalPort()
                    }
            }
        }
        .onChange(of: localPort) { _, _ in
            isValid = validateLocalPort() != nil
        }
    }

    private var remoteForm: some View {
        StyledForm {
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
                    .onChange(of: remoteHost) { _, _ in
                        resetRemoteStatus()
                    }

                TextField("Port", text: $remotePort)
                    .submitLabel(.done)
                    #if os(iOS)
                        .keyboardType(.numberPad)
                    #endif
                    .onChange(of: remotePort) { _, new in
                        remotePort = new.filter { $0.isNumber }
                        resetRemoteStatus()
                    }

                HStack(spacing: 8) {
                    Group {
                        switch remoteStatus {
                        case .idle:
                            EmptyView()
                        case .checking:
                            ProgressView()
                            Text("Checking if server is awake…")
                                .foregroundStyle(.secondary)
                        case .ok:
                            Label("Server is awake ✨", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .fail:
                            Label("No response from server. Maybe it’s chewing grass… 🦙🌱", systemImage: "xmark.octagon.fill")
                                .foregroundStyle(.red)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: remoteStatus)

                    if let remoteError, remoteStatus == .fail {
                        Text(remoteError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Poke") {
                        Task { await checkRemoteServer() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(remoteStatus == .checking || remoteHost.isEmpty || remotePort.isEmpty)
                }
            }
        }
        .onChange(of: remoteStatus) { _, new in
            switch new {
            case .ok:
                isValid = true
            default:
                isValid = false
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch mode {
        case .local:
            SetupFooterView {
                SetupFooterText("Valdis will run the Realtime server locally.")
                SetupFooterText("Choose a free port if 13434 is taken.")
            }
        case .remote:
            SetupFooterView {
                SetupFooterText("Keep Valdis running on a Mac and expose its Realtime server.")
                SetupFooterText("Enter its IP or hostname and port, then tap “Poke”.")
                HStack(spacing: 12) {
                    Link("Tailscale website", destination: URL(string: "https://tailscale.com/")!)
                        .font(.footnote)

                    Button {
                        // no-op; contextual menu provides actions
                    } label: {
                        Label("Tailscale serve help", systemImage: "questionmark.circle")
                            .font(.footnote)
                    }
                    .help(ServerDefaults.remoteHelpCommand)
                    .contextMenu {
                        Text("Expose local Realtime server via HTTPS:")
                        Text("\n\(ServerDefaults.remoteHelpCommand)")
                            .font(.system(.footnote, design: .monospaced))
                        Divider()
                        Button("Copy command") {
                            copyToPasteboard(ServerDefaults.remoteHelpCommand)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Lifecycle
    @MainActor
    private func bootstrap() {
        let usingLocal = deps.settings.isUsingLocalRealtimeServer
        mode = usingLocal ? .local : .remote
        localPort = String(deps.settings.realtimeLocalServerPort)
        remoteHost = deps.settings.realtimeRemoteServerHost
        remotePort = String(deps.settings.realtimeRemoteServerPort)

        if usingLocal {
            isValid = validateLocalPort() != nil
        } else if !remoteHost.isEmpty {
            Task { await checkRemoteServer() }
        } else {
            isValid = false
        }
    }

    @MainActor
    private func apply(mode: Mode) {
        deps.settings.isUsingLocalRealtimeServer = (mode == .local)
        switch mode {
        case .local:
            remoteStatus = .idle
            remoteError = nil
            isValid = validateLocalPort() != nil
        case .remote:
            resetRemoteStatus()
            if !remoteHost.isEmpty {
                Task { await checkRemoteServer() }
            }
        }
    }

    @MainActor
    private func applyLocalPort() {
        guard let port = validateLocalPort() else {
            isValid = false
            return
        }
        deps.settings.realtimeLocalServerPort = port
        isValid = true
    }

    private func validateLocalPort() -> Int? {
        return validateLocalPort(from: localPort)
    }

    private func validateLocalPort(from string: String) -> Int? {
        guard let port = Int(string), (1...65535).contains(port) else { return nil }
        return port
    }

    @MainActor
    private func checkRemoteServer() async {
        remoteStatus = .checking
        remoteError = nil

        deps.settings.isUsingLocalRealtimeServer = false
        deps.settings.realtimeRemoteServerHost = remoteHost

        guard let port = Int(remotePort), (1...65535).contains(port) else {
            remoteStatus = .fail
            remoteError = "Invalid port"
            deps.settings.realtimeRemoteServerPort = 0
            isValid = false
            return
        }

        deps.settings.realtimeRemoteServerPort = port

        guard let url = deps.settings.realtimeWebSocketURL else {
            remoteStatus = .fail
            remoteError = "Endpoint is incomplete"
            isValid = false
            return
        }

        do {
            try await ping(url: url)
            guard !Task.isCancelled else { return }
            remoteStatus = .ok
            remoteError = nil
        } catch {
            remoteStatus = .fail
            remoteError = error.localizedDescription
        }
    }

    @MainActor
    private func resetRemoteStatus() {
        remoteStatus = .idle
        remoteError = nil
        isValid = false
    }

    private func ping(url: URL) async throws {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        let task = session.webSocketTask(with: url)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        try await withTimeout(seconds: 4) {
            try await sendPingAsync(task: task)
        }
    }

    private func withTimeout<T>(seconds: Double, _ op: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                throw URLError(.timedOut)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func sendPingAsync(task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

private func copyToPasteboard(_ value: String) {
    #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    #elseif os(iOS)
        UIPasteboard.general.string = value
    #endif
}
