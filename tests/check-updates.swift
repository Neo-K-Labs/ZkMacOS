import AppKit
import CryptoKit
import Foundation

struct UpdateChecks {
    private actor VersionFeed {
        var engine = "2026.07.04"
        var checks = 0

        func requirements(includeRapid: Bool = true) -> ZeroKCompatibility.Requirements {
            checks += 1
            return .init(engine: engine, lobbyGame: "Zero-K v1.15",
                         chobbyIsCurrent: includeRapid ? true : nil)
        }

        func updateEngine() { engine = "2026.10.01" }
        func restoreEngine() { engine = "2026.07.04" }
    }

    private static func checkBuildIdentity() {
        let commit = String(repeating: "a", count: 40)
        var manifest = ["app_commit": commit, "app_version": "202611.30.4", "app_build": "15"]
        precondition(LauncherBuild(metadata: [:]).badge == "DEV")
        precondition(LauncherBuild(metadata: ["app_tag": "202612.12.0"]).badge == "DEV")
        precondition(LauncherBuild(metadata: manifest).badge == "DEV")
        manifest["app_tag"] = "202612.12.0"
        precondition(LauncherBuild(metadata: manifest).badge == "v202612.12.0")
        manifest["app_tag"] = "202612.12.0-2-g1234567"
        precondition(LauncherBuild(metadata: manifest).badge == "DEV")
        manifest["app_tag"] = nil
        manifest["release_version"] = "202611.30.4"
        precondition(LauncherBuild(metadata: manifest).badge == "DEV")
        manifest["build_kind"] = "release"
        let official = LauncherBuild(metadata: manifest)
        precondition(official.badge == "v202611.30.4" && official.commit == commit)
    }

    private static func checkShortcut() {
        var keys = DeveloperShortcut()
        func type(_ text: String, at start: TimeInterval = 0) -> [DeveloperShortcut.Action] {
            text.enumerated().map { keys.route(String($0.element), at: start + Double($0.offset) / 10) }
        }
        let ddd: [DeveloperShortcut.Action] = [.consume, .consume, .consume]
        precondition(type("ddd\r") == ddd + [.toggle])
        precondition(type("\r") == [.passThrough])
        precondition(type("ddd\u{3}") == ddd + [.toggle])
        precondition(type("dd\r") == [.consume, .consume, .passThrough])
        precondition(type("ddxd\r") == [.consume, .consume, .passThrough, .consume, .passThrough])
        precondition(type("dddd\r") == ddd + [.passThrough, .passThrough])
        precondition(type("dd") == [.consume, .consume] && type("d\r", at: 1.2) == [.consume, .passThrough])
        precondition(type("ddd") == ddd && type("\r", at: 1.3) == [.passThrough])
        precondition(keys.route("d", at: 0, repeated: true) == .passThrough)
        precondition(keys.route("d", at: 1) == .consume)
        for time in [1.2, 1.3, 2.5] { precondition(keys.route("d", at: time, repeated: true) == .consume) }
        precondition(type("\r", at: 2.6) == [.passThrough])
        precondition(type("dd") == [.consume, .consume] && keys.route("d", at: 0.2, modified: true) == .passThrough)
        precondition(type("\r") == [.passThrough])
        precondition(keys.route("d", at: 0, editing: true) == .passThrough)
        precondition(type("ddd") == ddd && keys.route("\r", at: 0.3, editing: true) == .passThrough)
        precondition(type("ddd") == ddd && keys.route("\r", at: 0.3, repeated: true) == .passThrough)
        precondition(type("\r") == [.passThrough])
    }

    @MainActor
    private static func checkChannels() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKey = signingKey.publicKey.rawRepresentation
        let stable = UpdateChannel.stableFeed
        precondition(stable.absoluteString == "https://github.com/Neo-K-Labs/ZkMacOS/releases/latest/download/appcast.xml")
        let stableOnly = await UpdateChannel.stable.selectFeed(publicKey: publicKey, installed: 15) { _ in
            preconditionFailure("Stable must not perform discovery")
        }
        precondition(stableOnly == stable)
        let tag = "202612.12.0"
        let other = "202612.11.0"
        let candidate = URL(string: "https://github.com/Neo-K-Labs/ZkMacOS/releases/download/\(tag)/appcast.xml")!
        let second = URL(string: "https://github.com/Neo-K-Labs/ZkMacOS/releases/download/\(other)/appcast.xml")!
        func feed(_ build: Int, _ version: String) throws -> Data {
            let signature = Data(repeating: 0, count: 64).base64EncodedString()
            let xml = Data("""
            <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
            <sparkle:version>\(build)</sparkle:version><sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
            <launcherSHA256>fixture</launcherSHA256>
            <enclosure sparkle:edSignature="\(signature)" url="https://github.com/Neo-K-Labs/ZkMacOS/releases/download/\(version)/Zero-K-macOS-arm64.dmg"/>
            </item></channel></rss>
            """.utf8)
            let ed = try signingKey.signature(for: xml).base64EncodedString()
            return xml + Data("<!-- sparkle-signatures:\nedSignature: \(ed)\nlength: \(xml.count)\n-->".utf8)
        }
        let published = try feed(15, tag)
        precondition(UpdateChannel.signedBuild(published, key: signingKey.publicKey, tag: tag, launcher: "fixture") == 15)
        precondition(UpdateChannel.signedBuild(published, key: signingKey.publicKey, tag: tag, launcher: "rebuild") == nil)
        precondition(UpdateChannel.signedBuild(published, key: signingKey.publicKey, tag: other, launcher: "fixture") == nil)
        func release(_ name: String) -> String {
            """
            {"draft":false,"prerelease":true,"tag_name":"\(name)","published_at":"2026-12-12T00:00:00Z",
             "assets":[{"name":"appcast.xml","state":"uploaded","browser_download_url":"https://example.invalid"},
             {"name":"Zero-K-macOS-arm64.dmg","state":"uploaded"}]}
            """
        }
        let invalid = [release("../evil"), release(tag + "?x"), release("202613.01.2"), release("202602.31.0"),
                       release(tag).replacingOccurrences(of: "false", with: "true"),
                       release(tag).replacingOccurrences(of: "true", with: "false"),
                       release(tag).replacingOccurrences(of: "appcast.xml", with: "missing"),
                       release(tag).replacingOccurrences(of: "uploaded", with: "new")]
        let list = Data(("[" + ([release(other), release(tag)] + invalid).joined(separator: ",") + "]").utf8)
        let good = try feed(16, tag)
        let baseline = try feed(15, "202611.30.4")
        func expect(_ expected: URL, _ latest: Data?, _ pre: Data?, extra: Data? = nil,
                    installed: Int = 14, metadata: Data? = nil) async {
            let result = await UpdateChannel.preRelease.selectFeed(publicKey: publicKey, installed: installed) { url in
                if url == UpdateChannel.releaseList { return metadata ?? list }
                if metadata != nil { preconditionFailure("Unexpected discovery request") }
                precondition([stable, candidate, second].contains(url))
                guard let body = url == stable ? latest : (url == candidate ? pre : extra) else {
                    throw URLError(.timedOut)
                }
                return body
            }
            precondition(result == expected)
        }
        await expect(candidate, baseline, good, installed: 15)
        await expect(second, baseline, good, extra: try feed(17, other))
        await expect(stable, try feed(17, "202612.13.0"), good)
        await expect(stable, good, good)
        await expect(stable, baseline, good, installed: 16)
        await expect(stable, baseline, nil)
        await expect(stable, nil, good)
        await expect(stable, baseline, try feed(17, other))
        await expect(stable, baseline, good + Data("tamper".utf8))
        await expect(stable, baseline, Data("<rss/>".utf8))
        var corrupt = good
        corrupt[12] ^= 1
        await expect(stable, baseline, corrupt)
        await expect(stable, corrupt, good)
        await expect(stable, baseline, good, metadata: Data("invalid".utf8))
        await expect(stable, baseline, good, metadata: Data(("[" + invalid.joined(separator: ",") + "]").utf8))
        let failed = await UpdateChannel.preRelease.selectFeed(publicKey: publicKey, installed: 1) { _ in
            throw URLError(.notConnectedToInternet)
        }
        precondition(failed == stable)

        let selection = UpdateFeedSelection()
        var completions = 0
        selection.prepare(.preRelease, discover: {
            try? await Task.sleep(for: .seconds(1))
            return candidate
        }) { preconditionFailure("Stale discovery completed") }
        await Task.yield()
        selection.prepare(.stable, discover: { preconditionFailure() }) { completions += 1 }
        precondition(selection.url == stable && completions == 1)
        await withCheckedContinuation { continuation in
            selection.prepare(.preRelease, discover: { second }) { continuation.resume() }
        }
        precondition(selection.url == second)
        selection.reset()
        precondition(selection.url == stable)
    }

    @MainActor
    private static func checkDeveloperSettings() async throws {
        let suite = "org.zerok.developer-test." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(false, forKey: GraphicalLauncher.Preference.steamLogin.rawValue)
        preferences.set(true, forKey: GraphicalLauncher.discordPromptSeenKey)
        let feed = VersionFeed()
        func launcher() -> GraphicalLauncher {
            GraphicalLauncher(fetchRequirements: { _ in await feed.requirements() },
                              preferences: preferences, isOnBattery: { false })
        }
        let model = launcher()
        precondition(!model.showsDeveloperSettings && model.updateChannel == .stable)
        model.toggleDeveloperSettings()
        model.setUpdateChannel(.preRelease)
        precondition(launcher().showsDeveloperSettings && launcher().updateChannel == .preRelease)
        setenv("COMPAT_CHECK", "TrUe", 1)
        model.setSkipNextLaunch(true)
        precondition(!model.skipNextLaunch && !model.canChangeBypass && model.checksEnabled)
        precondition(ZeroKCompatibility.checksEnabled(skippingNextLaunch: true))
        setenv("COMPAT_CHECK", "FaLsE", 1)
        precondition(!model.canChangeBypass && !model.checksEnabled)
        setenv("COMPAT_CHECK", "invalid", 1)
        precondition(ZeroKCompatibility.environmentOverride == nil)
        #if ZKMACOS_RELEASE
        precondition(model.canChangeBypass && model.checksEnabled)
        let initial = await model.checkCompatibility()
        precondition(initial && model.canPlay)
        await feed.updateEngine()
        model.setSkipNextLaunch(true)
        model.toggleDeveloperSettings()
        precondition(!model.showsDeveloperSettings && model.updateChannel == .preRelease && model.skipNextLaunch)
        precondition(!launcher().skipNextLaunch && !launcher().showsDeveloperSettings)
        precondition(model.compatibility == .bypassed && model.canPlay && !model.checksEnabled)
        model.setSkipNextLaunch(false)
        for _ in 0..<50 where model.compatibility != .outdated(["engine"]) {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(model.canPlay && model.offlineOnly && model.usesRecoverySchedule)
        model.setSkipNextLaunch(true)
        precondition(model.canPlay && !model.usesRecoverySchedule)
        let before = await feed.checks
        let started = try await model.play()
        let after = await feed.checks
        precondition(started && before == after && !model.skipNextLaunch && model.checksEnabled)
        for _ in 0..<60 where model.gameRunning || model.compatibility != .outdated(["engine"]) {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!model.gameRunning && model.canPlay && model.offlineOnly && model.compatibility == .outdated(["engine"]))
        let blocked = try await model.play()
        precondition(!blocked)

        let delayed = GraphicalLauncher(fetchRequirements: { _ in
            try await Task.sleep(for: .milliseconds(100))
            throw URLError(.timedOut)
        }, preferences: preferences)
        let pending = Task { await delayed.checkCompatibility() }
        while delayed.compatibility == .idle { await Task.yield() }
        delayed.setSkipNextLaunch(true)
        _ = await pending.value
        precondition(delayed.compatibility == .bypassed && !delayed.usesRecoverySchedule)
        #else
        precondition(!model.checksEnabled && !model.canChangeBypass)
        #endif
        model.setUpdateChannel(.stable)
        precondition(launcher().updateChannel == .stable)
        unsetenv("COMPAT_CHECK")
    }

    static func run() {
        checkBuildIdentity()
        checkShortcut()
        let bundle = URL(fileURLWithPath: "/Applications/Zero-K.app")
        for command in ["/Applications/Zero-K.app/Contents/Helpers/Spring.app/Contents/MacOS/spring",
                        "/Applications/Zero-K.app/Contents/Resources/client/Zero-K-Helper"] {
            precondition(GameFiles.gameProcessIDs(processes: "  42 " + command + "\n", bundle: bundle) == [42])
        }
        for command in ["/Applications/Zero-K.app/Contents/MacOS/Zero-K",
                        "/Applications/Zero-K.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
                        "/Applications/Other.app/Contents/Helpers/Spring.app/Contents/MacOS/spring",
                        "/Applications/Zero-K.app/Contents/Helpers/Spring.app/Contents/MacOS/spring-other", ""] {
            precondition(GameFiles.gameProcessIDs(processes: "42 " + command, bundle: bundle).isEmpty)
        }
        let moved = URL(fileURLWithPath: "/tmp/Renamed Game.app")
        precondition(GameFiles.gameProcessIDs(
            processes: "42 /tmp/Renamed Game.app/Contents/Helpers/Spring.app/Contents/MacOS/spring\n", bundle: moved) == [42])

        Task { @MainActor in
            do {
                try await checkChannels()
                try await checkLauncher()
                print("About shortcut, Developer settings, one-launch gate and signed channel selection passed")
                print("Startup and battery notices, version gate, launch and exit preferences, Steam selection, game settings, maintenance resets, and deferred update checks passed")
                exit(0)
            } catch {
                print(error)
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    @MainActor
    private static func checkLauncher() async throws {
        let files = FileManager.default
        let temporary = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = temporary.appendingPathComponent("Fixture.app")
        let contents = app.appendingPathComponent("Contents")
        let engine = contents.appendingPathComponent("Helpers/Spring.app/Contents/MacOS/spring")
        let helper = contents.appendingPathComponent("Resources/client/Zero-K-Helper")
        let data = temporary.appendingPathComponent("data")
        defer { try? files.removeItem(at: temporary) }
        let suite = "org.zerok.launcher-test." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(false, forKey: GraphicalLauncher.Preference.startSteam.rawValue)
        try files.createDirectory(at: engine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        let baseline = #"{"recoil":{"engine_version":"2026.07.04"},"chobby":{"upstream_base":"chobby","supported_game_version":"Zero-K v1.14.10"}}"#
        try Data(baseline.utf8).write(to: contents.appendingPathComponent("Resources/sources.lock.json"))

        let info = ["CFBundleIdentifier": "org.zerok.fixture", "CFBundleExecutable": "spring", "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("[\"1.0\"]".utf8).write(to: data.appendingPathComponent("startup-warning-versions.json"))
        try Data("VSync = 1\nMacAnnounceMarker = 0\n".utf8).write(to: data.appendingPathComponent("springsettings.cfg"))

        let engineScript = "#!/bin/sh\nprintf '%s\\n' \"$*\"\nsleep 2\n"
        let helperScript = "#!/bin/sh\nprintf '%s\\n' \"$SteamAppId:$ZEROK_ENGINE_PATH\" \"$ZEROK_STEAM_LOGIN:$ZEROK_WAIT_FOR_STEAM\" \"offline=$ZEROK_OFFLINE:$ZEROK_SUPPORTED_GAME:$ZEROK_FAST_CDN\"\nsleep 2\n"
        for (url, script) in [(engine, engineScript), (helper, helperScript)] {
            try Data(script.utf8).write(to: url)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        setenv("ZKMACOS_PAYLOAD_APP", app.path, 1)
        setenv("ZKMACOS_DATA_DIR", data.path, 1)
        preferences.set(true, forKey: GraphicalLauncher.discordPromptSeenKey)
        let gameFiles = GameFiles.locate()!
        try gameFiles.prepare()
        let engineConfig = data.appendingPathComponent("springsettings.cfg")
        var savedSettings = try GameFiles.configValues(at: engineConfig)
        precondition(savedSettings["MacFPSLimit"] == "60")
        try gameFiles.setGameSetting(.fpsLimit, value: 0)
        try gameFiles.prepare()
        savedSettings = try GameFiles.configValues(at: engineConfig)
        precondition(savedSettings["MacFPSLimit"] == "0")
        let (defaultProcess, defaultLog) = try gameFiles.makeProcess(engineOnly: false)
        try defaultLog.close()
        precondition(defaultProcess.environment?["ZEROK_FAST_CDN"] == "1")
        try gameFiles.setGameSetting(.fastCDN, value: 0)
        let (optedOutProcess, optedOutLog) = try gameFiles.makeProcess(engineOnly: false)
        try optedOutLog.close()
        precondition(optedOutProcess.environment?["ZEROK_FAST_CDN"] == "0")
        try gameFiles.setGameSetting(.fastCDN, value: 1)
        try files.removeItem(at: data.appendingPathComponent("log/launcher.log"))
        let manifest = """
        zkmenu:git:chobby,hash,,Chobby v1.14
        zkmenu:stable,hash,,Chobby v1.14
        zkmenu:git:old,old-hash,,Chobby v1.13
        zkmenu:git:new,new-hash,,Chobby v1.15
        """
        for (revision, isCurrent) in [("old", false), ("chobby", true), ("new", true)] {
            let stable = try ZeroKCompatibility.parseRapidRelease(Data(manifest.utf8), repository: "zkmenu", checking: revision)
            precondition(stable.name == "Chobby v1.14" && stable.revisions == ["chobby"])
            let satisfiesStable = try await ZeroKCompatibility.chobbyIsCurrent(revision, stable: stable, session: .shared)
            precondition(satisfiesStable == isCurrent)
        }
        let welcome = try ZeroKCompatibility.parseWelcome(Data(#"Welcome {"Engine":"engine","Game":"Zero-K v1","Version":"lobby-only"}"#.utf8))
        precondition(welcome.engine == "engine" && welcome.game == "Zero-K v1")

        let bundled = try ZeroKCompatibility.Baseline.load(from: contents.appendingPathComponent("Resources"))
        precondition(bundled.mismatches(with: .init(
            engine: "2026.07.03", lobbyGame: "Zero-K v1.14.9", chobbyIsCurrent: true
        )).isEmpty)
        precondition(bundled.mismatches(with: .init(
            engine: "2026.07.04", lobbyGame: "Zero-K v1.15", chobbyIsCurrent: false
        )) == ["Chobby"])
        precondition(bundled.mismatches(with: .init(
            engine: "2026.07.04", lobbyGame: "Zero-K v1.15", chobbyIsCurrent: nil
        )).isEmpty)
        precondition(bundled.mismatches(with: .init(
            engine: "2026.08.01", lobbyGame: "Zero-K v1.15", chobbyIsCurrent: nil
        )) == ["engine"])
        precondition(bundled.confirmedBlocks(.init(engine: "invalid", lobbyGame: "Zero-K v2", chobbyIsCurrent: nil)).isEmpty)
        precondition(bundled.confirmedBlocks(.init(engine: "2026.07.04", lobbyGame: "Zero-K v2", chobbyIsCurrent: true)).isEmpty)
        precondition(bundled.confirmedBlocks(.init(engine: "2026.08.01", lobbyGame: "Zero-K v2", chobbyIsCurrent: false,
                                                  chobbyVersion: "Chobby v1.20")) == ["engine": "2026.08.01", "chobby": "Chobby v1.20"])
        for (status, isCurrent) in [("ahead", true), ("identical", true), ("behind", false), ("diverged", false)] {
            let comparison = try ZeroKCompatibility.chobbyComparisonIsCurrent(Data("{\"status\":\"\(status)\"}".utf8))
            precondition(comparison == isCurrent)
        }

        unsetenv("COMPAT_CHECK")
        #if ZKMACOS_RELEASE
        precondition(ZeroKCompatibility.checksEnabled)
        #else
        precondition(!ZeroKCompatibility.checksEnabled)
        #endif
        try await checkDeveloperSettings()
        try? files.removeItem(at: data.appendingPathComponent("log/launcher.log"))
        setenv("COMPAT_CHECK", "true", 1)
        let feed = VersionFeed()
        let gate = GraphicalLauncher(fetchRequirements: { revision in
            precondition(revision == "chobby")
            return await feed.requirements()
        }, preferences: preferences)
        let startup = await gate.checkCompatibility()
        precondition(startup && gate.compatibility == .ready)
        await feed.updateEngine()
        let blocked = await gate.checkCompatibility()
        precondition(!blocked && !gate.gameRunning && gate.compatibility == .outdated(["engine"]))
        precondition(gate.usesRecoverySchedule && gate.offlineOnly && gate.canPlay)
        let checksAfterRetry = await feed.checks
        precondition(checksAfterRetry == 2)
        precondition(!files.fileExists(atPath: data.appendingPathComponent("log/launcher.log").path))
        await feed.restoreEngine()
        let recovered = await gate.checkCompatibility()
        precondition(recovered && !gate.usesRecoverySchedule && !gate.offlineOnly)

        let alternate = GraphicalLauncher(fetchRequirements: { _ in
            .init(engine: "2026.07.04", lobbyGame: "Zero-K v1.15", chobbyIsCurrent: false)
        })
        let alternateAllowed = await alternate.checkCompatibility()
        precondition(!alternateAllowed && alternate.compatibility == .outdated(["Chobby"]))
        let unavailable = GraphicalLauncher(fetchRequirements: { _ in throw ZeroKCompatibility.CheckError.timedOut })
        let unavailableAllowed = await unavailable.checkCompatibility()
        precondition(!unavailableAllowed)
        precondition(unavailable.usesRecoverySchedule)
        precondition(unavailable.compatibility == .unverified && unavailable.canPlay && unavailable.offlineOnly)

        let offlinePreferences = UserDefaults(suiteName: suite + ".offline")!
        defer { offlinePreferences.removePersistentDomain(forName: suite + ".offline") }
        offlinePreferences.set(true, forKey: GraphicalLauncher.discordPromptSeenKey)
        offlinePreferences.set(true, forKey: GraphicalLauncher.Preference.startOnLaunch.rawValue)
        offlinePreferences.set(true, forKey: GraphicalLauncher.Preference.steamLogin.rawValue)
        offlinePreferences.set(true, forKey: GraphicalLauncher.Preference.startSteam.rawValue)
        let offlineFeed = VersionFeed()
        await offlineFeed.updateEngine()
        let offlineLauncher = GraphicalLauncher(fetchRequirements: { _ in await offlineFeed.requirements() },
                                                 preferences: offlinePreferences, isOnBattery: { false })
        await offlineLauncher.handleStartup()
        precondition(offlineLauncher.offlineOnly && !offlineLauncher.gameRunning && !offlineLauncher.closeLauncherWindow)
        let offlineLog = data.appendingPathComponent("log/launcher.log")
        for automaticFallback in [true, false] {
            if !automaticFallback {
                await offlineFeed.restoreEngine()
                await offlineLauncher.checkCompatibility()
                precondition(!offlineLauncher.offlineOnly)
            }
            let checks = await offlineFeed.checks
            let started = try await offlineLauncher.play(offline: true)
            let afterLaunch = await offlineFeed.checks
            precondition(started && offlineLauncher.gameRunning && checks == afterLaunch)
            for _ in 0..<60 where offlineLauncher.gameRunning { try await Task.sleep(for: .milliseconds(100)) }
            let output = try String(contentsOf: offlineLog, encoding: .utf8)
            precondition(output.contains("0:0\noffline=1:Zero-K v1.14.10:1"))
            precondition(offlinePreferences.bool(forKey: GraphicalLauncher.Preference.steamLogin.rawValue))
            precondition(offlinePreferences.bool(forKey: GraphicalLauncher.Preference.startSteam.rawValue))
        }

        let compatible: @Sendable (String) async throws -> ZeroKCompatibility.Requirements = { _ in
            .init(engine: "2026.07.04", lobbyGame: "Zero-K v1.14.10", chobbyIsCurrent: true)
        }
        try await checkLaunchNotices(in: temporary.appendingPathComponent("notice-data"), fetchRequirements: compatible)
        try checkSettingsReset(in: temporary.appendingPathComponent("reset-data"), fetchRequirements: compatible)
        setenv("ZKMACOS_DATA_DIR", data.path, 1)

        var quits = 0
        preferences.set(true, forKey: GraphicalLauncher.Preference.closeOnGameExit.rawValue)
        let lobbyOnlyFeed = VersionFeed()
        let launcher = GraphicalLauncher(fetchRequirements: { _ in await lobbyOnlyFeed.requirements(includeRapid: false) },
                                         preferences: preferences,
                                         isOnBattery: { false }, terminateLauncher: { quits += 1 })
        UserDefaults.standard.set(64, forKey: "maximumMapCacheSizeMiB")
        launcher.loadGameSettings()
        precondition(launcher.gameValue(.retina) == 1)
        precondition(launcher.gameValue(.automaticCrashReports) == 1 && launcher.gameValue(.automaticErrorReports) == 1)
        launcher.setGameSetting(.reportReplay, value: 1)
        launcher.setGameSetting(.disableTelemetry, value: 1)
        precondition(launcher.gameValue(.disableTelemetry) == 1 && launcher.gameValue(.reportReplay) == 1)
        launcher.setGameSetting(.disableTelemetry, value: 0)
        precondition(launcher.gameValue(.trackpad) == 1 && launcher.gameValue(.mapCacheMiB) == 64)
        launcher.setGameSetting(.notch, value: 1)
        launcher.setGameSetting(.retina, value: 2)
        launcher.setGameSetting(.retina, value: 3)
        launcher.setGameSetting(.fpsLimit, value: 120)
        launcher.setGameSetting(.fpsLimit, value: 75)
        launcher.setGameSetting(.metalFX, value: 1)
        launcher.setGameSetting(.panSpeed, value: 1.25)
        launcher.setGameSetting(.mapCacheMiB, value: -1)
        precondition(launcher.gameValue(.mapCacheDays) == 90)
        launcher.setGameSetting(.mapCacheDays, value: 30)
        launcher.setGameSetting(.mapCacheDays, value: -1)
        launcher.setGameSetting(.mapCacheDays, value: 2.5)
        let gameSettings = try launcher.game?.gameSettings()
        precondition(gameSettings?[.notch] == 1 && gameSettings?[.retina] == 2)
        precondition(gameSettings?[.fpsLimit] == 120 && gameSettings?[.metalFX] == 1)
        precondition(gameSettings?[.panSpeed] == 1.25 && gameSettings?[.mapCacheMiB] == 64)
        precondition(gameSettings?[.mapCacheDays] == 30)
        launcher.setGameSetting(.mapCacheDays, value: 0)
        precondition(launcher.gameValue(.mapCacheDays) == 0)
        let managedMaps = data.appendingPathComponent("cache/downloaded-maps/maps")
        let manualMaps = data.appendingPathComponent("maps")
        for folder in [managedMaps, manualMaps] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let download = managedMaps.appendingPathComponent("download.sd7")
        let manual = manualMaps.appendingPathComponent("manual.sd7")
        try Data().write(to: download)
        try Data().write(to: manual)
        launcher.setGameSetting(.streamMaps, value: 1)
        try launcher.game?.clearStreamedMaps()
        precondition(!files.fileExists(atPath: download.path) && files.fileExists(atPath: manual.path))
        launcher.setGameSetting(.streamMaps, value: 0)
        let games = data.appendingPathComponent("games")
        let archive = games.appendingPathComponent("game.SD7")
        let unpacked = games.appendingPathComponent("development.sdd")
        let linked = games.appendingPathComponent("linked.sdz")
        let rapidFolders = ["packages", "pool", "rapid"].map { data.appendingPathComponent($0) }
        let trash = temporary.appendingPathComponent("test-trash")
        for folder in rapidFolders + [unpacked, trash] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: archive)
        try files.createSymbolicLink(at: linked, withDestinationURL: manual)
        func moveToTestTrash(_ file: URL) throws {
            try files.moveItem(at: file, to: trash.appendingPathComponent(file.lastPathComponent))
        }
        guard let game = launcher.game else { preconditionFailure("Expected the fixture game") }
        var count = try game.moveToTrash(.clearMapCache, trash: moveToTestTrash)
        precondition(count == 1 && files.fileExists(atPath: archive.path) && files.fileExists(atPath: manual.path))
        count = try game.moveToTrash(.clearMapCache, trash: moveToTestTrash)
        precondition(count == 0)
        try files.createSymbolicLink(at: managedMaps.deletingLastPathComponent(), withDestinationURL: manualMaps)
        count = try game.moveToTrash(.deleteGameFiles, trash: moveToTestTrash)
        precondition(count == 4 && files.fileExists(atPath: unpacked.path) && files.fileExists(atPath: linked.path))
        precondition(files.fileExists(atPath: manual.path) && files.fileExists(atPath: engine.path))
        precondition(launcher.canCleanGameFiles)
        let noFiles = try launcher.cleanGameFiles(.deleteGameFiles)
        precondition(noFiles == 0)
        launcher.loadAnnouncements()
        precondition(!launcher.announcesInChat && !launcher.marksStartLocation)
        launcher.setAnnouncement(.chat, enabled: true)
        precondition(launcher.announcesInChat && !launcher.marksStartLocation)
        let config = try String(contentsOf: data.appendingPathComponent("springsettings.cfg"), encoding: .utf8)
        precondition(config.contains("VSync = 1") && !config.contains("MacAnnounceChat"))

        let widgetPath = "LuaUI/Widgets/gui_macos_announcement.lua"
        let localWidget = data.appendingPathComponent(widgetPath)
        let bundledWidget = game.resources.appendingPathComponent("data/" + widgetPath)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("fixtures/legacy-macos-announcement.lua")
        let legacyWidget = try String(contentsOf: fixture, encoding: .utf8)
        try files.createDirectory(at: localWidget.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: bundledWidget.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacyWidget.utf8).write(to: localWidget)
        precondition(try! game.migrateAnnouncementWidget() == nil && files.fileExists(atPath: localWidget.path))
        try Data("-- Bundled widget\n".utf8).write(to: bundledWidget)

        let customWidget = Data((legacyWidget + "-- My settings\n").utf8)
        try customWidget.write(to: localWidget)
        precondition(try! game.migrateAnnouncementWidget() == localWidget)
        precondition(try! Data(contentsOf: localWidget) == customWidget)
        try files.removeItem(at: localWidget)
        try files.createSymbolicLink(at: localWidget, withDestinationURL: fixture)
        precondition(try! game.migrateAnnouncementWidget() == localWidget)
        precondition(try! files.destinationOfSymbolicLink(atPath: localWidget.path) == fixture.path)
        try files.removeItem(at: localWidget)

        // Chobby 9ba0503 shipped the same widget with two changes.
        let laterWidget = legacyWidget
            .replacingOccurrences(of: #"GetConfigInt("MacAnnounceChat", 1)"#, with: #"GetConfigInt("MacAnnounceChat", 0)"#)
            .replacingOccurrences(of: #", "Playing on ZkMacOS", false)"#, with: #", "Playing on MacOS", false)"#)
        try Data(laterWidget.utf8).write(to: localWidget)
        precondition(try! game.migrateAnnouncementWidget() == nil && !files.fileExists(atPath: localWidget.path))
        let backupDirectory = data.appendingPathComponent("migration-backup")
        let initialBackups = try files.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
        precondition(initialBackups.count == 1 && (try! Data(contentsOf: initialBackups[0])) == Data(laterWidget.utf8))
        try Data(legacyWidget.utf8).write(to: localWidget)
        launcher.setAnnouncement(.chat, enabled: false)
        launcher.setAnnouncement(.marker, enabled: true)
        let messageSettings = data.appendingPathComponent("macos-start-messages.cfg")
        let savedMessageSettings = try Data(contentsOf: messageSettings)

        let lobbyOnlyCheck = await launcher.checkCompatibility()
        precondition(lobbyOnlyCheck && launcher.compatibility == .ready && !launcher.usesRecoverySchedule)
        let launched = try await launcher.play()
        precondition(launched && launcher.gameRunning)
        precondition(!files.fileExists(atPath: localWidget.path))
        let backups = try files.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
        let backupContents = try Set(backups.map { try Data(contentsOf: $0) })
        precondition(backupContents == [Data(legacyWidget.utf8), Data(laterWidget.utf8)])
        precondition(try! Data(contentsOf: messageSettings) == savedMessageSettings)
        precondition(try! game.migrateAnnouncementWidget() == nil)
        precondition(try! files.contentsOfDirectory(atPath: backupDirectory.path).count == 2)
        let checksAfterPlay = await lobbyOnlyFeed.checks
        precondition(checksAfterPlay == 1, "Play should reuse a fresh successful check even when Rapid is unavailable")
        precondition(!launcher.canCleanGameFiles)
        let blockedCleanup = try launcher.cleanGameFiles(.deleteGameFiles)
        precondition(blockedCleanup == nil)
        let blockedReset = try launcher.resetSettings([.game, .lobby, .telemetry, .launcher])
        precondition(!blockedReset)
        launcher.setAnnouncement(.chat, enabled: false)
        launcher.setAnnouncement(.marker, enabled: true)
        launcher.setAnnouncementWording(.laptop)
        precondition(!launcher.announcesInChat && launcher.marksStartLocation)
        let announcements = try String(contentsOf: data.appendingPathComponent("macos-start-messages.cfg"), encoding: .utf8)
        precondition(announcements == "MacAnnounceChat = 0\nMacAnnounceMarker = 1\nMacAnnounceWording = 2\n")
        let reopened = GraphicalLauncher(fetchRequirements: compatible)
        reopened.loadAnnouncements()
        precondition(!reopened.announcesInChat && reopened.marksStartLocation && reopened.announcementWording == .laptop)
        precondition(!launcher.canEditGameSetting(.notch) && launcher.canEditGameSetting(.retina))
        precondition(launcher.canEditGameSetting(.metalFX) && launcher.canEditGameSetting(.trackpad))
        precondition(launcher.canEditGameSetting(.fpsLimit) && launcher.canEditGameSetting(.mapCacheMiB))
        precondition(launcher.canEditGameSetting(.mapCacheDays))
        precondition(!launcher.canEditGameSetting(.disableTelemetry) && launcher.canEditGameSetting(.reportReplay))
        launcher.setGameSetting(.disableTelemetry, value: 1)
        precondition(launcher.gameValue(.disableTelemetry) == 0)
        launcher.setGameSetting(.notch, value: 0)
        launcher.setGameSetting(.retina, value: 0)
        precondition(launcher.gameValue(.notch) == 1 && launcher.gameValue(.retina) == 2)
        precondition(launcher.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        var installs = 0
        precondition(launcher.deferInstallationUntilGameExits { installs += 1 })
        let duplicate = try await launcher.play()
        precondition(!duplicate && installs == 0)
        for _ in 0..<50 where installs == 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(installs == 1 && quits == 0 && !launcher.gameRunning)
        precondition(launcher.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        let log = data.appendingPathComponent("log/launcher.log")
        let helperLog = try String(contentsOf: log, encoding: .utf8)
        precondition(helperLog.contains("334920:" + engine.path) && helperLog.contains("1:0\noffline=0:"))

        preferences.set(true, forKey: GraphicalLauncher.Preference.startOnLaunch.rawValue)
        preferences.set(false, forKey: GraphicalLauncher.Preference.keepLauncherOpen.rawValue)
        let lobbyConfig = data.appendingPathComponent("LuaMenu/Config/IGL_data.lua")
        try files.createDirectory(at: lobbyConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "return {\n\twantAuthenticateWithSteam = false,\n}\n".write(to: lobbyConfig, atomically: true, encoding: .utf8)
        let startupFeed = VersionFeed()
        let autoLauncher = GraphicalLauncher(fetchRequirements: { _ in await startupFeed.requirements() },
                                             preferences: preferences, isOnBattery: { false }, terminateLauncher: { quits += 1 })
        await autoLauncher.handleStartup()
        precondition(autoLauncher.gameRunning && autoLauncher.closeLauncherWindow && autoLauncher.launchError == nil)
        autoLauncher.consumeCloseLauncherWindow()
        precondition(!autoLauncher.closeLauncherWindow)
        for _ in 0..<50 where quits == 0 { try await Task.sleep(for: .milliseconds(100)) }
        precondition(quits == 1 && !autoLauncher.gameRunning)
        precondition(try! String(contentsOf: log, encoding: .utf8).contains("0:0"))
        precondition(preferences.object(forKey: GraphicalLauncher.Preference.steamLogin.rawValue) as? Bool == false)
        await autoLauncher.handleStartup()
        let startupChecks = await startupFeed.checks
        precondition(!autoLauncher.gameRunning && startupChecks == 1, "Reopening the launcher must not repeat startup")
        preferences.set(false, forKey: GraphicalLauncher.Preference.closeOnGameExit.rawValue)

        try files.removeItem(at: helper)
        setenv("COMPAT_CHECK", "false", 1)
        try files.removeItem(at: contents.appendingPathComponent("Resources/sources.lock.json"))
        let fallback = GraphicalLauncher(fetchRequirements: { _ in
            preconditionFailure("Disabled compatibility checks should never fetch requirements")
        }, preferences: preferences, isOnBattery: { false })
        let skipped = await fallback.checkCompatibility()
        precondition(skipped && fallback.compatibility == .bypassed && !fallback.usesRecoverySchedule)
        let startedWithoutHelper = try await fallback.play()
        precondition(startedWithoutHelper && fallback.gameRunning)
        for _ in 0..<50 where fallback.gameRunning {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!fallback.gameRunning)
        let engineLog = try String(contentsOf: log, encoding: .utf8)
        precondition(engineLog.contains("--menu Chobby macos-source"))
        precondition(engineLog.contains("Steam helper unavailable"))
        setenv("COMPAT_CHECK", "true", 1)
        try Data(baseline.utf8).write(to: contents.appendingPathComponent("Resources/sources.lock.json"))

        // Exercise both the tracked helper and a separate bundled engine.
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: helper)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        try files.removeItem(at: engine)
        try files.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: engine)
        let killLauncher = GraphicalLauncher(fetchRequirements: compatible, preferences: preferences, isOnBattery: { false })
        let started = try await killLauncher.play()
        precondition(started && killLauncher.gameRunning)
        let runningEngine = Process()
        runningEngine.executableURL = engine
        runningEngine.arguments = ["30"]
        try runningEngine.run()
        defer { if runningEngine.isRunning { runningEngine.terminate() } }
        try killLauncher.killGame()
        for _ in 0..<30 where killLauncher.gameRunning || runningEngine.isRunning {
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!killLauncher.gameRunning && !runningEngine.isRunning)
        precondition(runningEngine.terminationReason == .uncaughtSignal && runningEngine.terminationStatus == SIGKILL)
    }

    @MainActor
    private static func checkSettingsReset(
        in data: URL, fetchRequirements: @escaping @Sendable (String) async throws -> ZeroKCompatibility.Requirements
    ) throws {
        let files = FileManager.default
        setenv("ZKMACOS_DATA_DIR", data.path, 1)
        let suite = "org.zerok.launcher-reset-test." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let launcher = GraphicalLauncher(fetchRequirements: fetchRequirements, preferences: preferences)
        guard let game = launcher.game else { preconditionFailure("Expected the fixture game") }

        func write(_ path: String, value: String = "fixture") throws {
            let file = data.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try value.write(to: file, atomically: true, encoding: .utf8)
        }
        func exists(_ path: String) -> Bool {
            files.fileExists(atPath: data.appendingPathComponent(path).path)
        }

        let defaults = game.resources.appendingPathComponent("defaults", isDirectory: true)
        try files.createDirectory(at: defaults, withIntermediateDirectories: true)
        try "VSync = 1\nMacRetinaMode = 1\n".write(to: defaults.appendingPathComponent("springsettings.cfg"),
                                                  atomically: true, encoding: .utf8)
        let gameFiles = ["macos-start-messages.cfg", "LuaUI/Config/ZK_data.lua", "uikeys.txt"]
        let lobbyFiles = ["LuaMenu/Config/IGL_data.lua", "LuaMenu/Config/IGL_order.lua", "chobby_config.json"]
        let keepFiles = ["Saves/campaign.lua", "demos/match.sdfz", "cache/downloaded-maps/maps/map.sd7", "games/game.sdz"]
        let notice = "startup-warning-versions.json"
        for path in gameFiles + lobbyFiles + keepFiles + [notice] { try write(path) }
        try write("springsettings.cfg", value: "VSync = 0\nMacRetinaMode = 2\nMacDisableAllTelemetry = 1\nMacReportReplay = 1\n")
        let trash = data.appendingPathComponent("fixture-trash")
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        func moveToTestTrash(_ file: URL) throws {
            try files.moveItem(at: file, to: trash.appendingPathComponent(file.lastPathComponent))
        }

        try game.resetSettings([.game], trash: moveToTestTrash)
        precondition(gameFiles.allSatisfy { !exists($0) } && (lobbyFiles + keepFiles + [notice]).allSatisfy(exists))
        let resetGame = try GameFiles.configValues(at: data.appendingPathComponent("springsettings.cfg"))
        precondition(resetGame["VSync"] == "1" && resetGame["MacRetinaMode"] == "1")
        precondition(resetGame["MacDisableAllTelemetry"] == "1" && resetGame["MacReportReplay"] == "1")
        let resetValues = try game.gameSettings()
        precondition(resetValues[.mapCacheMiB] == 10_240 && resetValues[.mapCacheDays] == 90)

        let resetTelemetry = try launcher.resetSettings([.telemetry])
        precondition(resetTelemetry && launcher.gameValue(.disableTelemetry) == 0)
        precondition(launcher.gameValue(.reportReplay) == 0 && launcher.gameValue(.automaticCrashReports) == 1 && launcher.gameValue(.automaticErrorReports) == 1)
        let config = try GameFiles.configValues(at: data.appendingPathComponent("springsettings.cfg"))
        precondition(config["VSync"] == "1" && config["MacRetinaMode"] == "1" && exists(notice))

        try game.resetSettings([.lobby, .launcher], trash: moveToTestTrash)
        precondition((lobbyFiles + [notice]).allSatisfy { !exists($0) } && keepFiles.allSatisfy(exists))
        preferences.set(true, forKey: GraphicalLauncher.discordPromptSeenKey)
        for preference in GraphicalLauncher.Preference.allCases {
            preferences.set(!preference.defaultValue, forKey: preference.rawValue)
        }
        preferences.set(false, forKey: "SUEnableAutomaticChecks")
        let resetLauncher = try launcher.resetSettings([.launcher])
        precondition(resetLauncher && !preferences.bool(forKey: GraphicalLauncher.discordPromptSeenKey))
        for preference in GraphicalLauncher.Preference.allCases {
            precondition(preferences.bool(forKey: preference.rawValue) == preference.defaultValue)
        }
        precondition(preferences.object(forKey: "SUEnableAutomaticChecks") == nil)
        let configAfter = try GameFiles.configValues(at: data.appendingPathComponent("springsettings.cfg"))
        precondition(configAfter == config && keepFiles.allSatisfy(exists))
    }

    @MainActor
    private static func checkLaunchNotices(
        in data: URL, fetchRequirements: @escaping @Sendable (String) async throws -> ZeroKCompatibility.Requirements
    ) async throws {
        setenv("ZKMACOS_DATA_DIR", data.path, 1)
        let suite = "org.zerok.launcher-notice-test." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(false, forKey: GraphicalLauncher.Preference.steamLogin.rawValue)

        let app = NSApplication.shared
        var notices: [[String]] = []
        let warning = ["Cancel", "I Understand"]
        let discord = ["No thanks", "OK"]
        let battery = ["OK"]
        let dismiss = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let view = app.modalWindow?.contentView else { return }
                let buttons = buttonTitles(in: view).sorted()
                guard !buttons.isEmpty else { return }
                precondition([warning, discord, battery].contains(buttons))
                notices.append(buttons)
                app.stopModal(withCode: buttons == discord ? .alertSecondButtonReturn : .alertFirstButtonReturn)
            }
        }
        RunLoop.main.add(dismiss, forMode: .modalPanel)
        defer { dismiss.invalidate() }

        var onBattery = true
        func newLauncher() -> GraphicalLauncher {
            GraphicalLauncher(fetchRequirements: fetchRequirements, preferences: preferences, isOnBattery: { onBattery })
        }

        let firstLaunch = newLauncher()
        await firstLaunch.handleStartup()
        precondition(notices == [warning, discord] && !firstLaunch.gameRunning)
        precondition(preferences.bool(forKey: GraphicalLauncher.discordPromptSeenKey))
        let acknowledged = data.appendingPathComponent("startup-warning-versions.json")
        let versions = try JSONDecoder().decode([String].self, from: Data(contentsOf: acknowledged))
        precondition(versions == ["1.0"])

        for count in 1...2 {
            let started = try await firstLaunch.play()
            precondition(started && notices == [warning, discord] + Array(repeating: battery, count: count))
            try firstLaunch.killGame()
        }

        let pluggedIn = newLauncher()
        onBattery = false
        await pluggedIn.handleStartup()
        let started = try await pluggedIn.play()
        precondition(started && notices == [warning, discord, battery, battery])
        try pluggedIn.killGame()

        try Data("[\"0.9\"]".utf8).write(to: acknowledged)
        preferences.set(true, forKey: GraphicalLauncher.Preference.startOnLaunch.rawValue)
        onBattery = true
        let updated = newLauncher()
        await updated.handleStartup()
        precondition(updated.gameRunning && notices == [warning, discord, battery, battery, warning, battery])
        try updated.killGame()
    }

    @MainActor
    private static func buttonTitles(in view: NSView) -> [String] {
        if let button = view as? NSButton { return [button.title] }
        return view.subviews.flatMap { buttonTitles(in: $0) }
    }
}
