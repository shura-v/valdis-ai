//
//  ServerConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-??.
//

import SwiftUI

struct ServerConnector<Content: View>: View {
    @EnvironmentObject private var deps: AppDependencies
    private let realtimeServer: RealtimeServerManager
    @State private var isConnecting = false
    @State private var connectionError: Error?
    @State private var uiInitialized = false
    @State private var uiPort: String = ""
    @State private var connectNonce: Int = 0
    @State private var lastAttemptPort: Int?
    @State private var lastErrorText: String?
    private let content: () -> Content

    init(server: RealtimeServerManager, @ViewBuilder content: @escaping () -> Content) {
        self.realtimeServer = server
        self.content = content
    }

    var body: some View {
        Group {
            if deps.settings.isUsingLocalRealtimeServer {
                SetupContainerView {
                    if isConnecting {
                        ProgressView("Connecting…")
                            .progressViewStyle(CircularProgressViewStyle())
                            .padding()
                    } else if connectionError != nil {
                        errorForm
                    } else {
                        content()
                    }
                }
            } else {
                content()
            }
        }
        .task(id: taskKey) {
            await connect()
        }
        .onAppear {
            if !uiInitialized {
                if deps.settings.isUsingLocalRealtimeServer {
                    uiPort = String(deps.settings.realtimeLocalServerPort)
                } else {
                    uiPort = String(deps.settings.realtimeRemoteServerPort)
                }
                uiInitialized = true
            }
        }
        .onChange(of: deps.settings.isUsingLocalRealtimeServer) { _, _ in
            uiPort = String(deps.settings.isUsingLocalRealtimeServer ? deps.settings.realtimeLocalServerPort : deps.settings.realtimeRemoteServerPort)
        }
        .onChange(of: deps.settings.realtimeLocalServerPort) { _, newValue in
            if deps.settings.isUsingLocalRealtimeServer {
                uiPort = String(newValue)
            }
        }
        .onChange(of: deps.settings.realtimeRemoteServerPort) { _, newValue in
            if !deps.settings.isUsingLocalRealtimeServer {
                uiPort = String(newValue)
            }
        }
    }

    private var errorForm: some View {
        Group {
            SetupContainerTitle("Realtime server")

            StyledForm {
                Text("Can't connect to Realtime server")
                    .font(.headline)
                Text("Make sure Valdis is running as a single instance.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Section {
                    TextField("Realtime port", text: $uiPort)
                        .submitLabel(.go)
                        .onChange(of: uiPort) { _, new in
                            uiPort = new.filter { $0.isNumber }
                        }
                        .onSubmit {
                            lastErrorText = nil
                            applyUIToSettings()
                            connectionError = nil
                            connectNonce += 1
                        }
                }

                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                            .font(.title3)
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(primaryErrorText)
                                .foregroundStyle(.red)
                                .font(.body.weight(.semibold))

                            if let detailedErrorText {
                                Text(detailedErrorText)
                                    .foregroundStyle(.secondary)
                                    .font(.footnote)
                            }
                        }

                        Spacer()

                        Button("Retry") {
                            lastErrorText = nil
                            applyUIToSettings()
                            connectionError = nil
                            connectNonce += 1
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isConnecting || uiPort.isEmpty)
                    }
                }
            }

        }
    }

    private func applyUIToSettings() {
        guard let p = Int(uiPort), (1...65535).contains(p) else { return }
        #if os(macOS)
            if deps.settings.isUsingLocalRealtimeServer {
                deps.settings.realtimeLocalServerPort = p
            } else {
                deps.settings.realtimeRemoteServerPort = p
            }
        #else
            deps.settings.realtimeRemoteServerPort = p
        #endif
    }

    private func userFacingError(_ error: Error, attemptedPort: Int? = nil) -> String {
        let ns = error as NSError
        let currentPort: Int =
            attemptedPort
            ?? Int(uiPort)
            ?? (deps.settings.isUsingLocalRealtimeServer
                ? deps.settings.realtimeLocalServerPort : deps.settings.realtimeRemoteServerPort)

        if let desc = (error as? LocalizedError)?.errorDescription, !desc.isEmpty { return desc }

        if ns.domain == "NIOCore.IOError" {
            switch ns.code {
            case Int(EADDRINUSE):
                return "Port \(currentPort) is already in use. Quit the other Valdis instance or change the port."
            case Int(EPERM):
                return "Operation not permitted for port \(currentPort). Try a port above 1024 or adjust permissions/firewall."
            case Int(EACCES):
                return "Permission denied for port \(currentPort). Try a port above 1024."
            case Int(ECONNREFUSED):
                return "Connection refused. The server on port \(currentPort) didn’t accept connections."
            case Int(ETIMEDOUT):
                return "Timed out while trying to connect to port \(currentPort)."
            default:
                break
            }
        }

        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case Int(EADDRINUSE):
                return "Port \(currentPort) is already in use. Quit the other Valdis instance or change the port."
            case Int(EACCES):
                return "Permission denied for port \(currentPort). Try a port above 1024."
            case Int(ECONNREFUSED):
                return "Connection refused. The server on port \(currentPort) didn’t accept connections."
            case Int(ETIMEDOUT):
                return "Timed out while trying to connect to port \(currentPort)."
            default:
                break
            }
        }
        return ns.localizedDescription
    }

    private var primaryErrorText: String {
        lastErrorText
            ?? connectionError.map { userFacingError($0, attemptedPort: lastAttemptPort) }
            ?? "Cannot start server."
    }

    private var detailedErrorText: String? {
        guard let error = connectionError else { return nil }
        let nsError = error as NSError

        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty,
           localized != primaryErrorText {
            return localized
        }

        let detailed = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if detailed.isEmpty || detailed == primaryErrorText { return nil }

        return detailed
    }

    @MainActor private func connect() async {
        if isConnecting { return }
        do {
            lastErrorText = nil
            let attemptedPort: Int = {
                #if os(macOS)
                    return deps.settings.isUsingLocalRealtimeServer
                        ? deps.settings.realtimeLocalServerPort : deps.settings.realtimeRemoteServerPort
                #else
                    return deps.settings.realtimeRemoteServerPort
                #endif
            }()
            lastAttemptPort = attemptedPort

            isConnecting = true
            defer { isConnecting = false }

            #if os(macOS)
                if deps.settings.isUsingLocalRealtimeServer {
                    try await realtimeServer.restart(port: deps.settings.realtimeLocalServerPort)
                } else {
                    await realtimeServer.shutdown()
                }
            #else
                await realtimeServer.shutdown()
            #endif

            if Task.isCancelled { throw RealtimeStartupError.cancelled }
        } catch {
            if deps.settings.isUsingLocalRealtimeServer {
                lastErrorText = userFacingError(error, attemptedPort: lastAttemptPort)
                connectionError = error
            } else {
                lastErrorText = nil
                connectionError = nil
            }
        }
    }

    private var key: ServerConnectorKey {
        .init(
            isLocal: deps.settings.isUsingLocalRealtimeServer,
            localPort: deps.settings.realtimeLocalServerPort,
            remoteHost: deps.settings.realtimeRemoteServerHost,
            remotePort: deps.settings.realtimeRemoteServerPort
        )
    }

    private var taskKey: String {
        "\(key.isLocal)-\(key.localPort)-\(key.remoteHost)-\(key.remotePort)-\(connectNonce)"
    }

    private struct ServerConnectorKey: Equatable {
        let isLocal: Bool
        let localPort: Int
        let remoteHost: String
        let remotePort: Int
    }

    private enum RealtimeStartupError: LocalizedError {
        case cancelled
        var errorDescription: String? {
            switch self {
            case .cancelled: return "Realtime connect cancelled."
            }
        }
    }
}
