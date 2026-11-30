import SwiftUI

#if !ZKMACOS_PACKAGED
@main
#endif
struct MyApp: App {
    @NSApplicationDelegateAdaptor(GraphicalLauncher.self) private var launcher
    @Environment(\.openSettings) private var openSettings
    @State private var selectedSettingsTab = LauncherSettingsView.SettingsTab.general

    var body: some Scene {
        Window("ZkMacOS Launcher", id: "launcher") {
            ContentView()
                .environmentObject(launcher)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About ZkMacOS") {
                    selectedSettingsTab = .about
                    openSettings()
                }
            }
        }

        Settings {
            LauncherSettingsView(selectedTab: $selectedSettingsTab)
                .environmentObject(launcher)
        }
    }
}
