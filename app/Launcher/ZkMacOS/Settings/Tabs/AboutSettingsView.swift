import AppKit
import SwiftUI

struct AboutSettingsView: View {
    @EnvironmentObject private var launcher: GraphicalLauncher
    var showsDance = false

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                Image("ZeroKEclipse")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 128, height: 128)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "apple.logo")
                            .font(.system(size: 32, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .offset(x: -10, y: -15)
                            .accessibilityHidden(true)
                    }
                    .accessibilityLabel("Zero-K eclipse logo")

                VStack(spacing: 2) {
                    Text("ZkMacOS")
                        .font(.title2.bold())
                    if launcher.updateChannel == .preRelease {
                        Text("Pre-release channel")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }
                    Text("By smallketchup82")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    aboutLink("Discord server", url: GraphicalLauncher.discordInvite) {
                        Image("DiscordOutline")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 18, height: 15)
                    }

                    aboutLink("GitHub repository", url: "https://github.com/Neo-K-Labs/ZkMacOS") {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                    }

                    aboutLink("Zero-K forum thread", url: "https://zero-k.info/Forum/Thread/40303") {
                        Image(systemName: "text.bubble")
                    }

                    aboutLink("Support on Ko-fi", url: "https://ko-fi.com/smallketchup82") {
                        Image(systemName: "cup.and.saucer")
                    }
                }
                .padding(.top, 16)

                versions
                    .padding(.top, 24)

                credits
                    .padding(.top, 24)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(alignment: .top) {
                RadialGradient(
                    colors: [
                        .yellow.opacity(0.22),
                        .orange.opacity(0.08),
                        .clear
                    ],
                    center: UnitPoint(x: 0.5, y: 0.20),
                    startRadius: 8,
                    endRadius: 210
                )
                .frame(height: 440)
            }
        }
        .overlay {
            if showsDance {
                AboutDanceImage()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var versions: some View {
        let game = launcher.game
        let baseline = game.flatMap { try? ZeroKCompatibility.Baseline.load(from: $0.resources) }
        let build = game.map { LauncherBuild.metadata(in: $0.bundle) } ?? [:]
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let updaterVersion = shortVersion.flatMap { version in
            buildNumber.map { "\(version) (build \($0))" }
        }
        let chobby = build["chobby_commit"].map { commit in
            "\(build["chobby_version"] ?? "macos-source") (\(commit.prefix(8)))"
        } ?? build["chobby_version"]
        let gameVersion = baseline?.chobby.supportedGameVersion.replacingOccurrences(
            of: "Zero-K ", with: "", options: .anchored
        )

        return VStack(alignment: .leading, spacing: 8) {
            Divider()

            Text("Version")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 4) {
                versionRow("Launcher", launcher.build.badge, help: "Release version or development build.")
                versionRow("Source commit", launcher.build.commit.map { String($0.prefix(12)) },
                           help: launcher.build.commit ?? "Launcher source revision unavailable.")
                versionRow("Sparkle", updaterVersion, help: "Bundle version and build number used for update checks.")
                if let game, game.bundle.bundleURL != Bundle.main.bundleURL {
                    versionRow("ZkMacOS", build["app_version"], help: "Version of the separate game payload.")
                }
                versionRow("Chobby", chobby, help: "Version and source revision of the bundled Zero-K lobby.")
                versionRow("Engine", build["engine_version"] ?? baseline?.recoil.engineVersion,
                           help: "Version of Recoil, the engine that runs Zero-K.")
                versionRow("Zero-K game", gameVersion,
                           help: "Version of the Zero-K gameplay content this port build supports.")
            }
            .font(.callout)
            .textSelection(.enabled)
        }
        .frame(maxWidth: 380, alignment: .leading)
    }

    private func versionRow(_ label: String, _ value: String?, help: String) -> some View {
        GridRow {
            Text(label)
                .help(help)
            Text(value ?? "Unavailable")
                .foregroundStyle(.secondary)
                .help(help)
        }
    }

    private var credits: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()

            Text("Credits & Attributions")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            Text("**Zero-K** · The Zero-K team and community created the game, lobby, and artwork.")

            Text("**Recoil** · The engine is developed by the Recoil contributors. Most of the recoil-side work was by [tomjn](https://github.com/tomjn).")

            Text("**Translation** · The Mesa, Zink, and KosmicKrisp projects for the graphics translation pipeline.")

            Text("**Supporting projects** · Thanks to the contributors behind Sparkle, SDL, .NET, Steamworks.NET, and the other libraries used by the port.")

            if let url = URL(string: "https://github.com/Neo-K-Labs/ZkMacOS/wiki/Licensing-and-Credits") {
                Link("Full credits and licenses", destination: url)
            }
        }
        .font(.callout)
        .frame(maxWidth: 380, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func aboutLink<Icon: View>(
        _ title: String,
        url: String,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        if let destination = URL(string: url) {
            Link(destination: destination) {
                Label {
                    Text(title)
                } icon: {
                    icon()
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .help(title)
        }
    }
}

private struct AboutDanceImage: NSViewRepresentable {
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.image = NSDataAsset(name: "RamAndRemDance").flatMap { NSImage(data: $0.data) }
        view.animates = true
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {}
}

#Preview("About") {
    AboutSettingsView()
        .environmentObject(GraphicalLauncher())
        .frame(width: 520, height: 520)
}
