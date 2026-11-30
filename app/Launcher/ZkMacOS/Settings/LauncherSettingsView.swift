import AppKit
import SwiftUI

struct LauncherSettingsView: View {
    enum SettingsTab {
        case general, game, telemetry, maintenance, about
    }

    @EnvironmentObject private var launcher: GraphicalLauncher
    @Binding var selectedTab: SettingsTab
    @State private var showsAboutDance = false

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
                KonamiCodeInput(onMatch: { showsAboutDance = true }, onClose: { showsAboutDance = false })
            }
        }
        .onChange(of: selectedTab) { showsAboutDance = false }
        .frame(width: 520, height: 520)
    }
}

private struct KonamiCodeInput: NSViewRepresentable {
    let onMatch: () -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> InputView {
        InputView()
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.onMatch = onMatch
        view.onClose = onClose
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
        private var monitor: Any?
        private var recentKeys: [Character] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopListening()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose),
                                                   name: NSWindow.willCloseNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.recordKey(event)
                return event
            }
        }

        func stopListening() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            recentKeys.removeAll()
        }

        @objc private func windowWillClose() {
            recentKeys.removeAll()
            onClose?()
        }

        private func recordKey(_ event: NSEvent) {
            guard let window, event.window === window, window.isKeyWindow, !event.isARepeat else { return }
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
