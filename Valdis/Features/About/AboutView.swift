import ComposableArchitecture
import Foundation
import SwiftUI

struct AboutView: View {
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    let appName: String
    @State private var info: AboutInfo

    init(appName: String) {
        self.appName = appName
        _info = State(initialValue: AboutInfo.placeholder(appName: appName))
    }

    var body: some View {
        #if os(iOS)
        let maxHeight: CGFloat = 240
        #else
        let maxHeight: CGFloat = 280
        #endif
        
        VStack(spacing: 24) {
            Family(
                maxHeight: maxHeight,
                shadowColor: .gray.opacity(0.22)
            )
            form
        }
        .padding(.top, 16)
        .padding(.bottom, 8)
        .task {
            info = await AboutInfo.make(appName: appName)
        }
    }

    private var form: some View {
        Form {
            Section("App") {
                LabeledContent("Version", value: info.version)
                LabeledContent("Build", value: info.build)
                LabeledContent("Distribution", value: info.distributionLabel)
                LabeledContent("System", value: info.systemLabel)

                LabeledContent("Copy system info") {
                    CopyToClipboardButton(
                        text: diagnosticsText(info: info),
                        help: "Copy system info",
                        buttonStyle: .borderless
                    )
                }
            }

            Section("Diagnostics") {
                Toggle(
                    "Debug logging",
                    isOn: Binding(
                        get: { appSettingsStore.isDebugLoggingEnabled },
                        set: { newValue in
                            appSettingsStore.send(.setDebugLoggingEnabled(newValue))
                        }
                    )
                )
                Text("Changes take effect after restarting the app.")
                    .foregroundStyle(.secondary)
                Text("Logs exclude sensitive content (prompts, context, and message text).")
                    .foregroundStyle(.secondary)
            }

            Section("Support") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(AppEnvironment.shared.appName) is a one-person project.")
                    Text("If it helps you, App Store reviews keep it moving — thank you.")
                }
                .fixedSize(horizontal: false, vertical: true)

                Button("Open website") {
                    openURL(AppEnvironment.shared.siteURL)
                }
            }

            Section("Feedback") {
                Text("Questions, issues, or feedback — I\u{00A0}read every message.")
                Button("Email me") {
                    openURL(AppEnvironment.shared.emailMeLink)
                }
                Button("Open issues") {
                    openURL(AppEnvironment.shared.issuesLink)
                }
            }

            Section("Credits") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(.init("Speech recognition and voice synthesis powered by [Argmax OSS](https://github.com/argmaxinc/argmax-oss-swift) (WhisperKit & TTSKit)"))
                    Text(.init("Markdown rendering powered by [MarkdownView](https://github.com/Lakr233/MarkdownView) by Lakr Aream"))
                    Text(.init("Avatars created with [Ready Player Me](https://readyplayer.me/)"))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .styledForm()
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func diagnosticsText(info: AboutInfo) -> String {
        [
            "Version \(info.version) (Build \(info.build)) — \(info.distributionLabel)",
            info.systemLabel,
        ].joined(separator: "\n")
    }
}
