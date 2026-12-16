import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher
    @AppStorage(GraphicalLauncher.Preference.showLauncherVersion.rawValue) private var showLauncherVersion = true
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        if let message = launcher.startupUpdateMessage {
            ProgressView(message)
                .frame(width: 300, height: 110)
        } else {
            launcherContent
                .overlay { Snowfall() }
        }
    }

    private var launcherContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                eclipseArtwork

                VStack(alignment: .leading, spacing: 12) {
                    Text("Zero-K")
                        .font(.system(size: 45, weight: .bold))
                        .tracking(-2.6)
                        .foregroundStyle(Color(red: 0.98, green: 0.96, blue: 0.92))
                        .accessibilityAddTraits(.isHeader)

                    HStack(spacing: 10) {
                        if launcher.gameRunning {
                            Button(role: .destructive, action: launcher.stopGame) {
                                Label("Kill", systemImage: "stop.fill")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.white)
                                    .frame(minWidth: 88)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(.red)
                            .help("Force quit Zero-K")
                        } else {
                            let offline = launcher.offlineOnly
                            Button {
                                Task { await launcher.launchGame(offline: offline) }
                            } label: {
                                Label(launcher.launching ? "Opening…" : (offline ? "Play Offline" : "Play"), systemImage: "play.fill")
                                    .fontWeight(.semibold)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .foregroundStyle(Color(red: 0.19, green: 0.13, blue: 0.04))
                                    .frame(minWidth: 88)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(Color(red: 1, green: 0.80, blue: 0.44))
                            .keyboardShortcut(.defaultAction)
                            .overlay {
                                if !offline && launcher.canPlay && !launcher.launching && !launcher.installingUpdate {
                                    PlayMenu(launcher: launcher)
                                }
                            }
                            .help(offline ? "Play without signing in" : "Right-click or hold to play offline")
                            .accessibilityAction(named: "Play Offline") {
                                Task { await launcher.launchGame(offline: true) }
                            }
                            .disabled(launcher.launching || launcher.installingUpdate || !launcher.canPlay)
                        }

                        SettingsLink {
                            Label("Settings", systemImage: "gearshape")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .help("Settings")
                    }
                    .controlSize(.extraLarge)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 23)
            .padding(.top, 4)

            compatibilityNotice
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 23)

            if let launchError = launcher.launchError {
                Text(launchError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 23)
                    .padding(.vertical, 8)
            }

            HStack {
                if showLauncherVersion {
                    Text(launcher.build.badge)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .frame(height: 30)
            .padding(.horizontal, 20)
        }
        .frame(width: 462)
        .background {
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [
                        Color(red: 0.13, green: 0.13, blue: 0.15),
                        Color(red: 0.09, green: 0.10, blue: 0.11)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [.orange.opacity(0.23), .orange.opacity(0.08), .clear],
                    center: UnitPoint(x: 115.0 / 310, y: 96.0 / 218),
                    startRadius: 5,
                    endRadius: 154
                )
                .frame(width: 310, height: 218)
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: launcher.closeLauncherWindow, initial: true) {
            if launcher.closeLauncherWindow {
                launcher.consumeCloseLauncherWindow()
                dismissWindow(id: "launcher")
            }
        }
    }

    @ViewBuilder
    private var compatibilityNotice: some View {
        switch launcher.compatibility {
        case .idle, .checking:
            Text("Checking Zero-K versions…")
                .foregroundStyle(.secondary)
        case .bypassed:
            Label("Version checks skipped. Multiplayer may be incompatible.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .ready:
            EmptyView()
        case .unverified:
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn’t verify Zero-K versions with the lobby. You can play campaign and skirmish offline. Missing files require internet access.")
                    .foregroundStyle(.secondary)
                recheckVersionsButton
            }
        case .outdated(let components):
            VStack(alignment: .leading, spacing: 8) {
                Text("Update ZkMacOS for multiplayer")
                    .fontWeight(.semibold)
                Text("This build doesn’t match the current Zero-K \(components.joined(separator: ", ")) requirements. Play campaign or skirmish offline, or check for updates in Settings.")
                    .foregroundStyle(.secondary)
                HStack {
                    if let invite = URL(string: GraphicalLauncher.discordInvite) {
                        Link("Neo-K Discord", destination: invite)
                    }
                    recheckVersionsButton
                }
            }
        case .unavailable(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .foregroundStyle(.secondary)
                recheckVersionsButton
            }
        }
    }

    private var recheckVersionsButton: some View {
        Button("Check Again") {
            Task { await launcher.checkCompatibility() }
        }
        .disabled(launcher.launching)
    }

    private var eclipseArtwork: some View {
        ZStack {
            Circle()
                .strokeBorder(.yellow.opacity(0.09))
                .frame(width: 184, height: 184)

            Circle()
                .strokeBorder(.yellow.opacity(0.17))
                .frame(width: 152, height: 152)

            Circle()
                .trim(from: 0, to: 0.30)
                .stroke(.yellow.opacity(0.20), lineWidth: 1)
                .frame(width: 183, height: 183)
                .rotationEffect(.degrees(43))

            Circle()
                .fill(.yellow.opacity(0.64))
                .frame(width: 4, height: 4)
                .offset(x: -65, y: -39)

            Circle()
                .fill(.yellow.opacity(0.45))
                .frame(width: 3, height: 3)
                .offset(x: 73, y: 18)

            Image("ZeroKEclipse")
                .resizable()
                .scaledToFit()
                .frame(width: 130, height: 130)
        }
        .accessibilityHidden(true)
    }
}

// Track the press in one place so releasing a held click cannot also activate Play.
private struct PlayMenu: NSViewRepresentable {
    let launcher: GraphicalLauncher

    func makeNSView(context: Context) -> PressView { PressView() }
    func updateNSView(_ view: PressView, context: Context) { view.launcher = launcher }

    final class PressView: NSView {
        weak var launcher: GraphicalLauncher?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                rightMouseDown(with: event)
                return
            }
            guard let window else { return }
            let deadline = Date(timeIntervalSinceNow: 0.5)
            while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged],
                                               until: deadline, inMode: .eventTracking, dequeue: true) {
                guard bounds.contains(convert(next.locationInWindow, from: nil)) else { return }
                if next.type == .leftMouseUp {
                    guard let launcher, !launcher.offlineOnly else { return }
                    Task { await launcher.launchGame() }
                    return
                }
            }
            rightMouseDown(with: event)
        }

        override func rightMouseDown(with event: NSEvent) {
            let menu = NSMenu()
            menu.addItem(withTitle: "Play Offline", action: #selector(playOffline), keyEquivalent: "").target = self
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func playOffline() {
            guard let launcher else { return }
            Task { await launcher.launchGame(offline: true) }
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(GraphicalLauncher())
}

private struct Snowfall: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private struct Flake {
        let x = CGFloat.random(in: 0...1)
        let y = CGFloat.random(in: 0...1)
        let depth = CGFloat.random(in: 0...1)
        let phase = CGFloat.random(in: 0...(2 * .pi))
    }

    private static let flakes = (0..<200).map { _ in Flake() }

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                Canvas { context, size in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    let count = Int(size.width * size.height / 2400)
                    let color: Color = colorScheme == .dark ? .white : Color(red: 0.45, green: 0.65, blue: 0.82)

                    for flake in Self.flakes.prefix(count) {
                        let radius = 0.7 + flake.depth * 1.3
                        let drift = sin(time * 0.7 + flake.phase) * 12
                        let x = flake.x * (size.width + 24) - 12 + drift
                        let progress = (flake.y + time * (0.04 + flake.depth * 0.07))
                            .truncatingRemainder(dividingBy: 1)
                        let y = progress * (size.height + 4) - 2
                        let bounds = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                        context.opacity = 0.18 + flake.depth * 0.45
                        context.fill(Path(ellipseIn: bounds), with: .color(color))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
