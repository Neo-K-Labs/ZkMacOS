import SwiftUI

struct TelemetrySettingsView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher

    private var disabled: Bool { launcher.gameValue(.disableTelemetry) == 1 }

    var body: some View {
        Form {
            Section("Automatic Reports") {
                telemetryToggle(.automaticCrashReports, "Automatically report crashes",
                                "Sends crash reports attributed to the launcher or the macOS game port. Turn this off to review a crash report before sending it.")
                telemetryToggle(.automaticErrorReports, "Automatically report errors",
                                "Sends recognized errors from the launcher and the macOS game port. Off by default.")
            }
            .disabled(disabled)

            Section("Optional Game Attachments") {
                Toggle("Include replay and game timestamp", isOn: preference(.reportReplay))
                    .disabled(!launcher.canEditGameSetting(.reportReplay))
                Toggle("Include full logs", isOn: preference(.reportLogs))
                    .disabled(!launcher.canEditGameSetting(.reportLogs))
                Toggle("Include screenshot", isOn: preference(.reportScreenshot))
                    .disabled(!launcher.canEditGameSetting(.reportScreenshot))
                Toggle("Include configuration data", isOn: preference(.reportConfiguration))
                    .disabled(!launcher.canEditGameSetting(.reportConfiguration))
            }
            .disabled(disabled)

            Section("Privacy") {
                telemetryToggle(.disableTelemetry, "Completely disable telemetry",
                                "Turns off all reports to Sentry. Quit Zero-K before changing this setting.")
                Text("ZkMacOS sends technical diagnostics to Sentry to help fix crashes and errors. Optional game files can contain player names, chat, and map markings. ZkMacOS does not collect routine usage analytics.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !CrashReporting.releaseBuild {
                    Text("Development builds save your preferences locally. Sentry uploads are available in production builds.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                if let error = launcher.gameSettingsError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Report a Bug…", action: launcher.reportBug)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .formStyle(.grouped)
        .onAppear { launcher.loadGameSettings() }
    }

    private func preference(_ setting: GameFiles.GameSetting) -> Binding<Bool> {
        Binding(
            get: { launcher.gameValue(setting) == 1 },
            set: { launcher.setGameSetting(setting, value: $0 ? 1 : 0) }
        )
    }

    private func telemetryToggle(_ setting: GameFiles.GameSetting, _ title: String, _ description: String) -> some View {
        Toggle(isOn: preference(setting)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!launcher.canEditGameSetting(setting))
    }
}

#Preview("Telemetry") {
    TelemetrySettingsView()
        .environmentObject(GraphicalLauncher())
        .frame(width: 520, height: 520)
}
