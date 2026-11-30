import SwiftUI

struct GeneralSettingsView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher
    @AppStorage(GraphicalLauncher.Preference.startOnLaunch.rawValue) private var startOnLaunch = false
    @AppStorage(GraphicalLauncher.Preference.keepLauncherOpen.rawValue) private var keepLauncherOpen = true
    @AppStorage(GraphicalLauncher.Preference.closeOnGameExit.rawValue) private var closeOnGameExit = false
    @AppStorage(GraphicalLauncher.Preference.steamLogin.rawValue) private var steamLogin = true
    @AppStorage(GraphicalLauncher.Preference.startSteam.rawValue) private var startSteamAutomatically = true
    @AppStorage(GraphicalLauncher.Preference.closeSteam.rawValue) private var closeSteamAutomatically = false

    var body: some View {
        Form {
            Section("Launcher") {
                Toggle("Automatically start Zero-K on launch", isOn: $startOnLaunch)
                Toggle("Close launcher after starting Zero-K", isOn: Binding(
                    get: { !keepLauncherOpen },
                    set: { keepLauncherOpen = !$0 }
                ))
                Toggle("Close launcher on game exit", isOn: $closeOnGameExit)
            }

            Section("Steam Integration") {
                Toggle(isOn: $steamLogin) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Log in with Steam")
                        Text("Use Steam to sign in to Zero-K. Quit Zero-K before changing this setting.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(launcher.gameRunning || launcher.launching)
                Toggle(isOn: $startSteamAutomatically) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Automatically start Steam")
                        Text("Starts Steam minimized and gives it time to sign in before Zero-K opens.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!steamLogin)
                Toggle(isOn: $closeSteamAutomatically) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Automatically close Steam")
                        Text("Quits Steam when Zero-K closes if this launcher started Steam for that session.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!steamLogin || !startSteamAutomatically)
            }

            Section("Updates") {
                Toggle("Install updates automatically", isOn: Binding(
                    get: { launcher.automaticChecks },
                    set: { launcher.setAutomaticChecks($0) }
                ))
                .disabled(!launcher.updatesAvailable)
                HStack {
                    Button("Check for Updates…", action: launcher.checkForUpdates)
                        .disabled(!launcher.canCheckForUpdates)

                    Spacer()

                    Text("Version \(launcher.version)")
                        .foregroundStyle(.secondary)
                }
                if !launcher.updatesAvailable {
                    Text("In-app updates are available in signed releases.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if launcher.automaticChecks && launcher.usesRecoverySchedule {
                    Text("During Zero-K downtime, the launcher checks for updates every 30 minutes while open.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

#Preview("General") {
    GeneralSettingsView()
        .environmentObject(GraphicalLauncher())
        .frame(width: 520, height: 620)
}
