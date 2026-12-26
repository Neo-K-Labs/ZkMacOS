import SwiftUI

struct MaintenanceSettingsView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher
    @State private var showsDeleteConfirmation = false
    @State private var action: GameFiles.MaintenanceAction = .clearMapCache
    @State private var showsResetSettings = false
    @State private var resetGroups: Set<GameFiles.SettingsReset> = []
    @State private var status: String?

    var body: some View {
        Form {
            Section("Game Files") {
                Button("Open Game Data Folder") {
                    do {
                        try launcher.openGameDataFolder()
                        status = nil
                    } catch {
                        status = "Couldn’t open the game data folder. \(error.localizedDescription)"
                    }
                }
                .disabled(launcher.game == nil)
            }

            Section {
                Button("Clear Map Cache", role: .destructive) {
                    action = .clearMapCache
                    showsDeleteConfirmation = true
                }
                Button("Delete Game Files", role: .destructive) {
                    action = .deleteGameFiles
                    showsDeleteConfirmation = true
                }
            }
            .tint(.red)
            .disabled(!launcher.canCleanGameFiles)

            Section("Settings") {
                Button("Reset Settings…") {
                    resetGroups.removeAll()
                    showsResetSettings = true
                }
                .disabled(!launcher.canCleanGameFiles)
            }

            if let status {
                Text(status)
                    .foregroundStyle(.secondary)
            } else if launcher.gameRunning {
                Text("Quit Zero-K to reset settings, clear the map cache, or delete game files.")
                    .foregroundStyle(.secondary)
            }
        }
        .alert(action == .clearMapCache ? "Clear Map Cache?" : "Delete Game Files?", isPresented: $showsDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                cleanGameFiles()
            }
        } message: {
            Text(action == .clearMapCache
                ? "Cached map downloads will move to the Trash. Maps in your Maps folder will stay there."
                : "Game archives, Rapid downloads, and cached maps will move to the Trash. Your settings, saves, replays, and Maps folder will be kept.")
        }
        .sheet(isPresented: $showsResetSettings) {
            resetSettingsSheet
        }
        .formStyle(.grouped)
    }

    private var resetSettingsSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reset Settings")
                .font(.headline)

            VStack(alignment: .leading, spacing: 12) {
                resetOption(.launcher, "Launcher", description: "Restores startup, Steam, and update preferences. Startup notices will appear again.")
                resetOption(.game, "Game", description: "Restores engine, graphics, input, map cache, start message, and in-game interface settings.")
                resetOption(.lobby, "Chobby Lobby", description: "Restores lobby preferences and clears saved sign-in.")
                resetOption(.telemetry, "Telemetry", description: "Enables usage, performance, crash and error reporting. Disables optional attachments.")
            }

            Text("Saves, replays, and downloaded content are kept.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showsResetSettings = false }
                    .keyboardShortcut(.cancelAction)
                Button("Reset Selected", role: .destructive, action: resetSettings)
                    .disabled(resetGroups.isEmpty || !launcher.canCleanGameFiles)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private func resetOption(_ group: GameFiles.SettingsReset, _ title: String, description: String) -> some View {
        Toggle(isOn: Binding(
            get: { resetGroups.contains(group) },
            set: { isSelected in
                if isSelected { resetGroups.insert(group) }
                else { resetGroups.remove(group) }
            }
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func resetSettings() {
        do {
            if try launcher.resetSettings(resetGroups) {
                status = "Selected settings were reset."
            } else {
                status = "Quit Zero-K and wait for any launcher update to finish before resetting settings."
            }
        } catch {
            status = "Couldn’t finish resetting settings. \(error.localizedDescription)"
        }
        showsResetSettings = false
    }

    private func cleanGameFiles() {
        do {
            guard let count = try launcher.cleanGameFiles(action) else {
                status = "Quit Zero-K and wait for any launcher update to finish before trying again."
                return
            }
            switch (action, count) {
            case (.clearMapCache, 0): status = "The map cache is already empty."
            case (.clearMapCache, _): status = "Moved the map cache to the Trash."
            case (.deleteGameFiles, 0): status = "No eligible game files were found."
            case (.deleteGameFiles, _): status = "Moved game files to the Trash."
            }
        } catch {
            status = "Couldn’t finish moving files to the Trash. \(error.localizedDescription)"
        }
    }
}

#Preview("Maintenance") {
    MaintenanceSettingsView()
        .environmentObject(GraphicalLauncher())
        .frame(width: 520, height: 520)
}
