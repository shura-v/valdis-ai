import Foundation
import SwiftUI

struct AboutView: View {
    @Environment(\.openURL) private var openURL

    let appName: String
    @State private var info: AboutInfo

    init(appName: String) {
        self.appName = appName
        _info = State(initialValue: AboutInfo.placeholder(appName: appName))
    }

    var body: some View {
        Group {
            family
            form
        }
        .padding(.top, 16)
        .padding(.bottom, 8)
        .task {
            info = await AboutInfo.make(appName: appName)
        }
    }

    private var family: some View {
        ZStack(alignment: .bottom) {
            Ellipse()
                .fill(.gray.opacity(0.12))
                .frame(height: 28)
                .frame(maxWidth: 500)
                .blur(radius: 6)
                .offset(y: 8)

            Image("Family")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 280)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 32)
                .accessibilityHidden(true)
        }
    }

    private var form: some View {
        Form {
            Section("App") {
                LabeledContent("Version", value: info.version)
                LabeledContent("Build", value: info.build)
                LabeledContent("Distribution", value: info.distributionLabel)
                LabeledContent("System", value: info.systemLabel)

                LabeledContent("Copy diagnostics") {
                    CopyToClipboardButton(
                        text: diagnosticsText(info: info),
                        help: "Copy diagnostics",
                        buttonStyle: .borderless
                    )
                }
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
                HStack {
                    Button("Email me") {
                        openURL(AppEnvironment.shared.emailMeLink)
                    }
                    Button("Open issues") {
                        openURL(AppEnvironment.shared.issuesLink)
                    }
                }
            }

            Section("Credits") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(.init("Speech recognition powered by [WhisperKit](https://github.com/argmaxinc/WhisperKit) by Argmax"))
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
