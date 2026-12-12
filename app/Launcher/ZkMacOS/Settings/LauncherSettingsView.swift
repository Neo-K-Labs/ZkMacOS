import AppKit
import SwiftUI

struct LauncherSettingsView: View {
    enum SettingsTab {
        case general, game, telemetry, maintenance, about
    }

    @EnvironmentObject private var launcher: GraphicalLauncher
    @Binding var selectedTab: SettingsTab
    @State private var showsAboutDance = false
    @State private var feedback: String?

    var body: some View {
        if let message = launcher.startupUpdateMessage {
            ProgressView(message)
                .frame(width: 300, height: 110)
        } else {
            settingsTabs
        }
    }

    private var settingsTabs: some View {
        TabView(selection: $selectedTab) {
            Tab("General", systemImage: "gearshape.fill", value: .general) {
                GeneralSettingsView()
            }

            Tab("Game", systemImage: "gamecontroller.fill", value: .game) {
                GameSettingsView()
            }

            Tab("Telemetry", systemImage: "hand.raised.fill", value: .telemetry) {
                TelemetrySettingsView()
            }

            Tab("Maintenance", systemImage: "wrench.and.screwdriver.fill", value: .maintenance) {
                MaintenanceSettingsView()
            }

            Tab("About", systemImage: "info.circle.fill", value: .about) {
                AboutSettingsView(showsDance: showsAboutDance)
            }
        }
        .background {
            if selectedTab == .about {
                AboutInput(onMatch: { showsAboutDance = true }, onClose: {
                    showsAboutDance = false
                    feedback = nil
                }, toggleDeveloper: {
                    launcher.toggleDeveloperSettings()
                    feedback = launcher.showsDeveloperSettings ? "Developer settings enabled in General" : "Developer settings hidden"
                })
            }
        }
        .overlay(alignment: .bottom) {
            if let feedback {
                Text(feedback)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
                    .allowsHitTesting(false)
                    .task(id: feedback) {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        self.feedback = nil
                    }
            }
        }
        .onChange(of: selectedTab) {
            showsAboutDance = false
            feedback = nil
        }
        .frame(width: 520, height: 520)
    }
}

private struct AboutInput: NSViewRepresentable {
    let onMatch: () -> Void
    let onClose: () -> Void
    let toggleDeveloper: () -> Void

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.onMatch = onMatch
        view.onClose = onClose
        view.toggleDeveloper = toggleDeveloper
    }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopListening()
    }

    final class InputView: NSView {
        private static let code: [Character] = [
            KeyEquivalent.upArrow.character, KeyEquivalent.upArrow.character,
            KeyEquivalent.downArrow.character, KeyEquivalent.downArrow.character,
            KeyEquivalent.leftArrow.character, KeyEquivalent.rightArrow.character,
            KeyEquivalent.leftArrow.character, KeyEquivalent.rightArrow.character, "b", "a"
        ]

        var onMatch: (() -> Void)?
        var onClose: (() -> Void)?
        var toggleDeveloper: (() -> Void)?
        private var shortcut = DeveloperShortcut()
        private var monitor: Any?
        private var recentKeys: [Character] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopListening()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose),
                                                   name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(resetInput),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.consumeKey(event) == true ? nil : event
            }
        }

        func stopListening() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            resetInput()
        }

        @objc private func resetInput() {
            shortcut = DeveloperShortcut()
            recentKeys.removeAll()
        }

        @objc private func windowWillClose() {
            resetInput()
            onClose?()
        }

        private func consumeKey(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.isKeyWindow else { return false }
            let editing = (window.firstResponder as? NSText)?.isEditable == true
                || (window.firstResponder as? NSControl)?.currentEditor() != nil
            let modified = !event.modifierFlags.intersection([.command, .control, .option, .shift, .function, .capsLock]).isEmpty
            switch shortcut.route(event.charactersIgnoringModifiers ?? "", at: event.timestamp,
                                  repeated: event.isARepeat, modified: modified, editing: editing) {
            case .consume:
                recentKeys.removeAll()
                return true
            case .toggle:
                recentKeys.removeAll()
                toggleDeveloper?()
                return true
            case .passThrough:
                if !editing && !event.isARepeat { recordKey(event) }
                return false
            }
        }

        private func recordKey(_ event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let characters = event.charactersIgnoringModifiers?.lowercased(),
                  characters.count == 1, let key = characters.first else {
                recentKeys.removeAll()
                return
            }
            recentKeys.append(key)
            if recentKeys.count > Self.code.count { recentKeys.removeFirst() }
            if recentKeys == Self.code {
                recentKeys.removeAll()
                onMatch?()
            }
        }
    }
}

#Preview {
    @Previewable @State var selectedTab = LauncherSettingsView.SettingsTab.general
    LauncherSettingsView(selectedTab: $selectedTab)
        .environmentObject(GraphicalLauncher())
}
