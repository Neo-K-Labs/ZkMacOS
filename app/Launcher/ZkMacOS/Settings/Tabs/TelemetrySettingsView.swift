import SwiftUI

struct TelemetrySettingsView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher
    @State private var showsUsage = false

    private var disabled: Bool { launcher.gameValue(.disableTelemetry) == 1 }

    var body: some View {
        Form {
            Section("Privacy") {
                telemetryToggle(.disableTelemetry, "Completely disable telemetry",
                                "Stops Sentry, including usage statistics, alerts and bug reports. Quit the game before changing this setting.")
                if !CrashReporting.releaseBuild {
                    Text("Development and self-compiled builds never start Sentry.")
                } else if !disabled && launcher.lowDataMode {
                    Text("Telemetry is paused for Low Data Mode. It resumes automatically when the network allows it.")
                } else if !disabled && !launcher.reportingAvailable {
                    Text("Sentry is inactive. Only verified public GitHub releases can send telemetry. Verification retries on network changes and the next launch.")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        showsUsage.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .frame(width: 10)
                                .rotationEffect(.degrees(showsUsage ? 90 : 0))
                                .accessibilityHidden(true)
                            Text("Usage and performance")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showsUsage ? "Expanded" : "Collapsed")

                    if showsUsage {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sentry counts launcher visits using a random installation ID. It receives versions, session status, timings and launch outcomes, including basic chip, memory and macOS groups. A launch succeeds when the Chobby lobby loads.")
                            Text("Confirmed compatibility blocks on the latest stable release are reported even when automatic errors are off. These measurements do not include your account, chat or gameplay.")
                            Text("Technical reports include your Mac model, chip, memory and macOS version. Sentry receives your connection IP.")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                    }
                }
            }

            Section("Automatic Reports") {
                telemetryToggle(.automaticCrashReports, "Automatically report crashes",
                                "Sends crash reports attributed to the launcher or the macOS game port. Turn this off to review a crash report before sending it.")
                telemetryToggle(.automaticErrorReports, "Automatically report errors",
                                "Sends recognized launcher and port errors, plus Apple diagnostics for hangs, high CPU use and disk writes. Restart to activate newly enabled Apple diagnostics.")
            }
            .disabled(disabled)

            Section("Optional Game Attachments") {
                Text("Selected files may be sent automatically with game reports. Logs, replays, screenshots and settings can reveal names, chat or other private details.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

            Section {
                if let error = launcher.gameSettingsError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Report a Bug to Sentry…", action: launcher.reportBug)
                    .disabled(disabled || !launcher.reportingAvailable)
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
