import SwiftUI

struct GameSettingsView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher
    @State private var cacheLimit = ""
    @State private var cacheAge = ""
    @FocusState private var editingCacheSetting: GameFiles.GameSetting?

    var body: some View {
        Form {
            Section("Display") {
                Toggle(isOn: gameToggle(.notch)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Notchful Fullscreen")
                        Text("Uses the screen area around the camera housing in fullscreen. Quit Zero-K to change this setting.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!launcher.canEditGameSetting(.notch))

                VStack(alignment: .leading, spacing: 3) {
                    Picker("FPS Limit", selection: gameInteger(.fpsLimit)) {
                        Text("Refresh Rate").tag(0)
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                        Text("120 FPS").tag(120)
                        Text("Unlimited").tag(-1)
                    }
                    .pickerStyle(.menu)
                    Text("Limits how often Zero-K draws a frame. Unlimited turns off display pacing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(!launcher.canEditGameSetting(.fpsLimit))

                VStack(alignment: .leading, spacing: 3) {
                    Picker("Retina mode", selection: gameInteger(.retina)) {
                        Text("Off").tag(0)
                            .disabled(launcher.gameRunning)
                        Text("Interface Only").tag(1)
                        Text("Full Retina").tag(2)
                    }
                    .pickerStyle(.menu)
                    .disabled(!launcher.canEditGameSetting(.retina))

                    Text("Interface Only keeps text and UI sharp. Full Retina also renders the world at Retina resolution. Quit Zero-K to switch Retina on or off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                settingToggle(.metalFX, "MetalFX Upscaling",
                              "Upscales the game world in Interface Only Retina mode. The interface stays at native resolution.")
            }

            Section("Input") {
                settingToggle(.trackpad, "Trackpad camera controls",
                              "Pan with two fingers, pinch to zoom, and hold Option while swiping with two fingers to tilt.")
                Group {
                    settingToggle(.threeFingerTilt, "Three-finger tilt",
                                  "Swipe with three fingers to tilt the camera without holding Option.")
                    settingToggle(.reversePan, "Reverse camera pan",
                                  "Reverses camera panning relative to the macOS scroll direction.")
                    settingToggle(.cameraMomentum, "Camera momentum",
                                  "Lets the camera continue panning briefly after you lift your fingers.")
                    sensitivity(.panSpeed, "Pan sensitivity")
                    sensitivity(.zoomSpeed, "Pinch sensitivity")
                    sensitivity(.tiltSpeed, "Tilt sensitivity")
                }
                .disabled(launcher.gameValue(.trackpad) == 0)
            }

            Section("Downloads & Storage") {
                settingToggle(.fastCDN, "ZkLib CDN Downloads",
                              "Uses ZkLib for available Zero-K game versions, maps and replays. Games use Rapid when it can reuse cached files or the mirror fails. Quit Zero-K to change this setting.")

                settingToggle(.streamMaps, "Stream Maps",
                              "Keeps downloaded maps temporarily on disk. The cache is cleared as you switch maps, leave a room, or quit Zero-K. Maps may need to be downloaded again.")

                cacheField(.mapCacheMiB, "Maximum map cache size", unit: "MiB", text: $cacheLimit,
                           description: "Enter 0 for unlimited. Zero-K removes older downloads first and keeps the current map available.")
                cacheField(.mapCacheDays, "Remove unused maps after", unit: "days", text: $cacheAge,
                           description: "Uses the last play date, or the download date if there’s no play history. Enter 0 to turn this off.")
            }

            Section("Start Messages") {
                Toggle(isOn: Binding(
                    get: { launcher.announcesInChat },
                    set: { launcher.setAnnouncement(.chat, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Game start warning")
                        Text("Sends a message to *all* chat at the beginning of a match.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { launcher.marksStartLocation },
                    set: { launcher.setAnnouncement(.marker, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Game start map marker")
                        Text("Shares a map marker at your commander’s start location.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Picker("Message wording", selection: Binding(
                        get: { launcher.announcementWording },
                        set: { launcher.setAnnouncementWording($0) }
                    )) {
                        Text("ZkMacOS").tag(GameFiles.AnnouncementWording.zkMacOS)
                        Text("macOS").tag(GameFiles.AnnouncementWording.macOS)
                        Text("Laptop").tag(GameFiles.AnnouncementWording.laptop)
                    }
                    .pickerStyle(.menu)
                    Text("Changes how the start warning and map marker identify your setup.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let error = launcher.settingsError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(launcher.game == nil || launcher.installingUpdate)
            .onAppear { launcher.loadAnnouncements() }

            Section("Experimental") {
                Toggle(isOn: gameToggle(.hdr)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("HDR Output")
                        Text("Shows the game’s HDR lighting on a supported display. Zero-K uses SDR when HDR is unavailable.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!launcher.canEditGameSetting(.hdr))

                settingToggle(.gpuSharing, "GPU Resource Sharing",
                              "Shares textures between the graphics engine and Metal to reduce pixel transfers through the CPU.")
                settingToggle(.displayLink, "DisplayLink Frame Pacing",
                              "Times frame starts to the display’s refresh cycle. Unlimited FPS takes precedence.")
            }

            if let error = launcher.gameSettingsError {
                Section {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { launcher.loadGameSettings() }
    }

    private func gameToggle(_ setting: GameFiles.GameSetting) -> Binding<Bool> {
        Binding(
            get: { launcher.gameValue(setting) == 1 },
            set: { launcher.setGameSetting(setting, value: $0 ? 1 : 0) }
        )
    }

    private func gameInteger(_ setting: GameFiles.GameSetting) -> Binding<Int> {
        Binding(
            get: { Int(launcher.gameValue(setting)) },
            set: { launcher.setGameSetting(setting, value: Double($0)) }
        )
    }

    private func settingToggle(_ setting: GameFiles.GameSetting, _ title: String, _ description: String) -> some View {
        Toggle(isOn: gameToggle(setting)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!launcher.canEditGameSetting(setting))
    }

    private func sensitivity(_ setting: GameFiles.GameSetting, _ title: String) -> some View {
        let value = launcher.gameValue(setting)
        return Stepper {
            LabeledContent(title, value: value.formatted(.number.precision(.fractionLength(1...2))) + "×")
        } onIncrement: {
            launcher.setGameSetting(setting, value: min(10, (value * 10 + 1).rounded() / 10))
        } onDecrement: {
            launcher.setGameSetting(setting, value: max(0.05, (value * 10 - 1).rounded() / 10))
        }
        .disabled(!launcher.canEditGameSetting(setting))
    }

    private func cacheField(_ setting: GameFiles.GameSetting, _ title: String, unit: String,
                            text: Binding<String>, description: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    TextField("\(title) in \(unit)", text: text)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .focused($editingCacheSetting, equals: setting)
                        .onSubmit { editingCacheSetting = nil }

                    Text(unit)
                        .foregroundStyle(.secondary)
                }
            }
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!launcher.canEditGameSetting(setting) || launcher.gameValue(.streamMaps) == 1)
        .onChange(of: launcher.gameValue(setting), initial: true) {
            if editingCacheSetting != setting { text.wrappedValue = String(Int(launcher.gameValue(setting))) }
        }
        .onChange(of: editingCacheSetting) { previous, _ in
            guard previous == setting else { return }
            if let value = Double(text.wrappedValue.trimmingCharacters(in: .whitespaces)),
               value != launcher.gameValue(setting), setting.accepts(value) {
                launcher.setGameSetting(setting, value: value)
            }
            text.wrappedValue = String(Int(launcher.gameValue(setting)))
        }
    }
}

#Preview("Game") {
    GameSettingsView()
        .environmentObject(GraphicalLauncher())
        .frame(width: 520, height: 520)
}
