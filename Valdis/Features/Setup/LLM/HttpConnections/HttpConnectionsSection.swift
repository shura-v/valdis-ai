import ComposableArchitecture
import SwiftUI

struct HttpConnectionsSection: View {
    @Bindable var store: StoreOf<HttpConnectionsFeature>

    var body: some View {
        Section("HTTP Connections") {
            ForEach(store.connections) { connection in
                HStack {
                    VStack(alignment: .leading) {
                        if !connection.alias.isEmpty {
                            Text(verbatim: connection.alias)
                        }
                        Text(verbatim: connection.baseURL.nonEmpty ?? "Base URL required")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        store.send(.editTapped(connection.id))
                    } label: {
                        Label("Edit connection", systemImage: "info.circle")
                            .imageScale(.large)
                    }
                    Button(role: .destructive) {
                        store.send(.deleteTapped(connection.id))
                    } label: {
                        Label("Delete connection", systemImage: "trash")
                    }
                }
                .disabled(!store.canModify)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            Button("Add Connection", systemImage: "plus") { store.send(.addTapped) }
                .disabled(!store.canModify)
            if let error = store.storageError {
                Label(error.userFacingMessage, systemImage: "exclamationmark.triangle")
                    .help(error.debugDetails ?? "")
                Button("Reload Connections") { store.send(.reload) }
            }
        }
        .disabled(store.isBusy)
        .onAppear { store.send(.reload) }
    }
}

struct HttpConnectionsSheetView: View {
    let store: StoreOf<HttpConnectionsFeature>
    let onDone: () -> Void

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                HStack {
                    Text("HTTP Connections")
                        .font(.headline)
                    Spacer()
                    Button("Done", action: onDone)
                        .keyboardShortcut(.cancelAction)
                        .disabled(store.isBusy)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Divider()
                Form {
                    HttpConnectionsSection(store: store)
                }
                .styledForm()
            }
            .frame(minWidth: 420, minHeight: 320)
            .interactiveDismissDisabled(store.isBusy)
            .httpConnectionsPresentation(store: store)
        #else
            NavigationStack {
                Form {
                    HttpConnectionsSection(store: store)
                }
                .styledForm()
                .navigationTitle("HTTP Connections")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone)
                            .disabled(store.isBusy)
                    }
                }
            }
            .interactiveDismissDisabled(store.isBusy)
            .httpConnectionsPresentation(store: store)
        #endif
    }
}

extension View {
    func httpConnectionsPresentation(store: StoreOf<HttpConnectionsFeature>, isActive: Bool = true) -> some View {
        modifier(HttpConnectionsPresentationModifier(store: store, isActive: isActive))
    }
}

private struct HttpConnectionsPresentationModifier: ViewModifier {
    @Bindable var store: StoreOf<HttpConnectionsFeature>
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: isActive ? $store.scope(\.editor, action: \.editor) : .constant(nil)) { editor in
                HttpConnectionEditorView(store: editor)
                    .disabled(store.isBusy)
                    .interactiveDismissDisabled(store.isBusy)
            }
            .alert(isActive ? $store.scope(\.deleteAlert, action: \.deleteAlert) : .constant(nil))
    }
}

private struct HttpConnectionEditorView: View {
    @Bindable var store: StoreOf<HttpConnectionEditorFeature>

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                Text(store.connectionID == nil ? "Add HTTP Connection" : "Edit HTTP Connection")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.top, .horizontal], 20)
                    .padding(.bottom, 8)
                editorForm
                Divider()
                HStack {
                    Spacer()
                    Button("Cancel") { store.send(.cancelTapped) }
                        .keyboardShortcut(.cancelAction)
                    Button("Save") { store.send(.saveTapped) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .frame(minWidth: 420, minHeight: 380)
        #else
            NavigationStack {
                editorForm
                    .navigationTitle(store.connectionID == nil ? "Add Connection" : "Edit Connection")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { store.send(.cancelTapped) }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { store.send(.saveTapped) }
                        }
                    }
            }
        #endif
    }

    private var editorForm: some View {
        Form {
            Section {
                TextField("Alias", text: $store.alias)
                SecureField("API Key", text: $store.apiKey)
                    .textContentType(.password)
                    .disabled(store.removeAPIKey)
                if store.hasAPIKey {
                    Toggle("Remove API key", isOn: $store.removeAPIKey)
                }
            } footer: {
                if store.removeAPIKey {
                    Text("Saving will remove the key from this connection.")
                } else if store.hasAPIKey {
                    Text("Leave API Key blank to keep the current key setting.")
                } else {
                    Text("Alias and API Key are optional.")
                }
            }
            Section {
                Picker("API Type", selection: $store.apiType) {
                    Text("Choose an API type").tag(nil as LlmAPIType?)
                    ForEach(LlmAPIType.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(Optional(type))
                    }
                }
                TextField("Base URL", text: $store.baseURL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
            } footer: {
                Text(prefixHint)
            }
            if let error = store.storageError {
                Label(error.userFacingMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .help(error.debugDetails ?? "")
            }
            if let message = store.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
        .styledForm()
    }

    private var prefixHint: String {
        switch store.apiType {
        case .completions: "Include the API prefix (usually /v1). Requests append /chat/completions."
        case .responses: "Include the API prefix (usually /v1). Requests append /responses."
        case .anthropic: "Enter the server prefix without /v1. Requests append /v1/messages."
        case nil: "Choose the protocol your endpoint supports. Its request path is appended to the Base URL."
        }
    }
}
