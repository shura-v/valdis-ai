//
//  ServerSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 23.09.2025.
//


import Observation
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

fileprivate enum DefaultValues {
    static let tailscaleServeCommand = "tailscale serve --bg --https 13434 127.0.0.1:13434"
}

struct RemoteServerSetupView: View {
    @Binding var isValid: Bool
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject private var assistantService: AssistantService
    @State private var host: String = ""
    @State private var port: String = "13434"
    @State private var isChecking = false
    @State private var status: Status? = nil

    enum Status {
        case ok, fail
    }

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupContainerTitle("Poke your server")
            form
            Spacer()
            footer
        }
        .onAppear {
            self.host = deps.settings.realtimeRemoteServerHost
            self.port = String(deps.settings.realtimeRemoteServerPort)
            
            if (!self.host.isEmpty) {
                Task {
                    await onPoke()
                }
            }
        }
    }

    private var form: some View {
        StyledForm {
            Section {
                TextField("Server host", text: $host)
                    .submitLabel(.next)
                    .disableAutocorrection(true)
                    #if os(iOS)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                    #endif

                TextField("Port", text: $port)
                    .submitLabel(.done)
                    #if os(iOS)
                        .keyboardType(.numberPad)
                    #endif

                HStack(spacing: 8) {
                    Group {
                        if isChecking {
                            ProgressView()
                            Text("Checking if server is awake…")
                                .foregroundStyle(.secondary)
                        } else {
                            switch status {
                            case .ok:
                                Label(
                                    "Server is awake ✨",
                                    systemImage: "checkmark.circle.fill"
                                )
                                .foregroundStyle(.green)
                            case .fail:
                                Label(
                                    "No response from server",
                                    systemImage: "xmark.octagon.fill"
                                )
                                .foregroundStyle(.red)
                            case .none:
                                EmptyView()
                            }
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: status)

                    Spacer()

                    Button("Poke") {
                        Task { await onPoke() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isChecking || host.isEmpty || port.isEmpty)
                }
            }
        }
    }

    private var footer: some View {
        SetupFooterView {
            SetupFooterText("Valdis needs a running Realtime server.")
            SetupFooterText("Keep Valdis running on a Mac and enter its IP or hostname here.")
            HStack(spacing: 12) {
                Link("Tailscale website", destination: URL(string: "https://tailscale.com/")!)
                    .font(.footnote)

                Button {
                    // no-op; contextual menu provides actions
                } label: {
                    Label("Tailscale serve help", systemImage: "questionmark.circle")
                        .font(.footnote)
                }
                .help(DefaultValues.tailscaleServeCommand)
                .contextMenu {
                    Text("Expose local Realtime server via HTTPS:")
                    Text("\n\(DefaultValues.tailscaleServeCommand)")
                        .font(.system(.footnote, design: .monospaced))
                    Divider()
                    Button("Copy command") {
                        copyToPasteboard(DefaultValues.tailscaleServeCommand)
                    }
                }
            }
        }
    }

    // MARK: - Actions
    @MainActor
    private func onPoke() async {
        isChecking = true
        defer { isChecking = false }

        guard !Task.isCancelled else { return }

        deps.settings.realtimeRemoteServerHost = host

        // Validate port strictly; fail fast if invalid
        guard let parsedPort = validPort(from: port) else {
            status = .fail
            isValid = false
            return
        }
        deps.settings.realtimeRemoteServerPort = parsedPort
        
        guard let url = deps.settings.realtimeWebSocketURL else {
            status = .fail
            isValid = false
            return
        }

        // Session with short timeouts to avoid hanging
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        let session = URLSession(configuration: cfg)
        let task = session.webSocketTask(with: url)
        task.resume()

        do {
            try await withTimeout(seconds: 4) {
                try await sendPingAsync(task: task)
            }
            guard !Task.isCancelled else { return }
            status = .ok
            isValid = true
        } catch {
            status = .fail
            isValid = false
        }

        task.cancel(with: .goingAway, reason: nil)
    }

    private func validPort(from s: String) -> Int? {
        guard let p = Int(s), (1...65535).contains(p) else { return nil }
        return p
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

    func sendPingAsync(task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

    private func copyToPasteboard(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = s
        #endif
    }
