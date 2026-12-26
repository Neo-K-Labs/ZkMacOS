import AppKit
import Combine
@preconcurrency import Sentry
import IOKit.ps
import Network
import SwiftUI
#if ZKMACOS_PACKAGED
import Sparkle
#endif

// Read only the launcher's own manifest. An Xcode launcher can use a
// separately built game payload whose source revision is different.
struct LauncherBuild {
    let commit: String?
    let version: String?

    init(metadata: [String: String]) {
        commit = metadata["app_commit"].flatMap { $0.wholeMatch(of: #/[0-9a-f]{40}/#) == nil ? nil : $0 }
        let assigned = metadata["build_kind"] == "release" ? metadata["release_version"] : nil
        if commit != nil, let label = assigned ?? metadata["app_tag"],
           label.wholeMatch(of: #/[0-9]{6}\.[0-9]{2}\.(0|[1-9][0-9]*)/#) != nil {
            version = label
        } else {
            version = nil
        }
    }

    var badge: String { version.map { "v\($0)" } ?? "DEV" }

    static func metadata(in bundle: Bundle) -> [String: String] {
        guard let url = bundle.url(forResource: "port-build", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}

@MainActor
final class GraphicalLauncher: NSObject, NSApplicationDelegate, ObservableObject {
    static let discordInvite = "https://nk.smkt.ca"
    static let discordPromptSeenKey = "hasSeenDiscordSupportPrompt"

    enum Compatibility: Equatable {
        case idle, checking, ready, bypassed, unverified
        case outdated([String])
        case unavailable(String)
    }

    enum Preference: String, CaseIterable {
        case startOnLaunch = "startZeroKAutomatically"
        case keepLauncherOpen
        case closeOnGameExit = "closeLauncherOnGameExit"
        case steamLogin
        case startSteam = "startSteamAutomatically"
        case closeSteam = "closeSteamAutomatically"
        case showLauncherVersion

        var defaultValue: Bool {
            self == .keepLauncherOpen || self == .steamLogin || self == .startSteam || self == .showLauncherVersion
        }
    }

    @Published private(set) var showsDeveloperSettings: Bool
    @Published private(set) var updateChannel: UpdateChannel
    @Published private(set) var skipNextLaunch = false
    @Published private(set) var compatibility: Compatibility = .idle
    @Published private(set) var gameRunning = false
    @Published private(set) var launching = false
    @Published private(set) var installingUpdate = false
    @Published private(set) var updatesAvailable = false
    @Published private(set) var discoveringUpdate = false
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticChecks = false
    #if ZKMACOS_PACKAGED
    @Published private(set) var startupUpdateMessage: String? =
        Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") == nil ? nil : "Checking for updates…"
    #else
    let startupUpdateMessage: String? = nil
    #endif
    @Published private(set) var announcesInChat = false
    @Published private(set) var marksStartLocation = true
    @Published private(set) var announcementWording: GameFiles.AnnouncementWording = .macOS
    @Published private(set) var settingsError: String?
    @Published private(set) var gameSettingsError: String?
    @Published private(set) var launchError: String?
    @Published private(set) var closeLauncherWindow = false
    @Published private var gameValues: [GameFiles.GameSetting: Double] = [:]
    @Published private var gameSettingRequests: [GameFiles.GameSetting: String] = [:]

    let game = GameFiles.locate()
    private var process: Process?
    private var startedSteam: NSRunningApplication?
    private var handledStartup = false
    private var compatibilityGeneration = 0
    private var lastCompatibleCheck: ContinuousClock.Instant?
    private let network = NWPathMonitor()
    private var acknowledgedStartupNotices = false
    private var showedAnnouncementOverrideWarning = false
    private var gameTimer: Timer?
    private var recoveryTimer: Timer?
    private var reportTimer: Timer?
    private var reporting: CrashReporting?
    @Published private(set) var lowDataMode = false
    @Published private(set) var reportingAvailable = false
    private var startupTrace: (any Sentry.Span)?
    private var updateTrace: (any Sentry.Span)?
    private var settingTraces: [GameFiles.GameSetting: any Sentry.Span] = [:]
    private var reportingTask: Task<Void, Never>?
    private var pendingInstall: (() -> Void)?
    private let fetchRequirements: (@Sendable (String) async throws -> ZeroKCompatibility.Requirements)?
    private let preferences: UserDefaults
    private let isOnBattery: @MainActor () -> Bool
    private let terminateLauncher: @MainActor () -> Void

    override convenience init() {
        self.init(fetchRequirements: nil)
    }

    init(fetchRequirements: (@Sendable (String) async throws -> ZeroKCompatibility.Requirements)?,
         preferences: UserDefaults = .standard,
         isOnBattery: @escaping @MainActor () -> Bool = {
             guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                   let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
             return source as String == kIOPSBatteryPowerValue
         },
         terminateLauncher: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) }) {
        self.fetchRequirements = fetchRequirements
        self.preferences = preferences
        showsDeveloperSettings = preferences.bool(forKey: "showsDeveloperSettings")
        updateChannel = preferences.string(forKey: "updateChannel").flatMap(UpdateChannel.init) ?? .stable
        self.isOnBattery = isOnBattery
        self.terminateLauncher = terminateLauncher
        super.init()
    }

    func toggleDeveloperSettings() {
        showsDeveloperSettings.toggle()
        preferences.set(showsDeveloperSettings, forKey: "showsDeveloperSettings")
    }

    var canChangeChannel: Bool {
        #if ZKMACOS_PACKAGED
        if updatesAvailable && (updateSessionActive || updater.sessionInProgress) { return false }
        #endif
        return !installingUpdate && pendingInstall == nil
    }

    func setUpdateChannel(_ channel: UpdateChannel) {
        guard channel != updateChannel, canChangeChannel else { return }
        updateChannel = channel
        preferences.set(channel.rawValue, forKey: "updateChannel")
        #if ZKMACOS_PACKAGED
        cancelDiscovery()
        scheduleDiscovery()
        #endif
    }

    var offlineOnly: Bool {
        switch compatibility {
        case .unverified, .outdated: true
        default: false
        }
    }

    var canPlay: Bool { offlineOnly || compatibility == .ready || compatibility == .bypassed }
    var checksEnabled: Bool { ZeroKCompatibility.checksEnabled(skippingNextLaunch: skipNextLaunch) }
    var canChangeBypass: Bool {
        ZeroKCompatibility.environmentOverride == nil && ZeroKCompatibility.checksEnabled
            && !launching && !gameRunning && !installingUpdate
    }

    func setSkipNextLaunch(_ skip: Bool) {
        guard canChangeBypass, skipNextLaunch != skip else { return }
        skipNextLaunch = skip
        compatibilityGeneration += 1
        lastCompatibleCheck = nil
        setRecoverySchedule(active: false)
        if skip, game != nil {
            compatibility = .bypassed
        } else {
            compatibility = .idle
            Task { await checkCompatibility() }
        }
    }

    private func enabled(_ preference: Preference) -> Bool {
        let key = preference.rawValue
        return preferences.object(forKey: key) == nil ? preference.defaultValue : preferences.bool(forKey: key)
    }

    let build = LauncherBuild(metadata: LauncherBuild.metadata(in: .main))

    #if ZKMACOS_PACKAGED
    private let updateRequestID = UUID().uuidString
    private lazy var updater: SPUUpdater = {
        let driver = LauncherUpdateDriver(hostBundle: .main, delegate: nil)
        driver.automaticUpdatesEnabled = { [weak self] in self?.updater.automaticallyChecksForUpdates == true }
        return SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
    }()
    private let feeds = UpdateFeedSelection()
    private var scheduledCheck: Date?
    private var prefetch: Task<Void, Never>?
    private var sessionObservation: NSKeyValueObservation?
    @Published private var updateSessionActive = false
    private var updateObservation: NSKeyValueObservation?
    private var automaticChecksObservation: NSKeyValueObservation?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        umask(0o077)
        startReporting()
        refreshGameState()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .unsatisfied else { return }
            Task { @MainActor [weak self] in
                guard let self, self.compatibility == .ready else { return }
                self.lastCompatibleCheck = nil
                self.compatibility = .unverified
                self.setRecoverySchedule(active: true)
            }
        }
        network.start(queue: .main)
        if let game {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(displaySettingApplied),
                name: Notification.Name("org.zerok.macos.displaySettingApplied"), object: game.displaySettingsID
            )
        }
        #if ZKMACOS_PACKAGED
        if startupUpdateMessage != nil && updateChannel == .preRelease && updater.automaticallyChecksForUpdates {
            // Sparkle starts its own scheduler on the next run loop after start().
            feeds.prepare(updateChannel) { [weak self] in
                guard let self else { return }
                self.refreshGameState()
                if !self.startUpdater() { self.finishStartingLauncher() }
            }
            return
        }
        if startUpdater() { return }
        #endif
        finishStartingLauncher()
    }

    private func finishStartingLauncher() {
        #if ZKMACOS_PACKAGED
        startupUpdateMessage = nil
        #endif

        reportTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.reporting?.scan() }
        }
        Task {
            await reportingTask?.value
            startupTrace?.finish(status: .ok)
            startupTrace = nil
            await handleStartup()
        }
    }

    #if ZKMACOS_PACKAGED
    // Returns true when the launcher should wait for the startup update cycle.
    private func startUpdater() -> Bool {
        guard startupUpdateMessage != nil else { return false }
        do {
            try updater.start()
        } catch {
            NSLog("Couldn’t start Sparkle: %@", error.localizedDescription)
            return false
        }
        let notifications = DistributedNotificationCenter.default()
        notifications.addObserver(self, selector: #selector(checkForUpdates),
                                  name: Notification.Name("org.zerok.macos.checkForUpdates"), object: updateRequestID)
        notifications.addObserver(self, selector: #selector(toggleAutomaticChecks),
                                  name: Notification.Name("org.zerok.macos.toggleAutomaticChecks"), object: updateRequestID)
        notifications.addObserver(self, selector: #selector(requestAutomaticChecks),
                                  name: Notification.Name("org.zerok.macos.requestAutomaticChecks"), object: updateRequestID)
        updatesAvailable = true
        sessionObservation = updater.observe(\.sessionInProgress, options: [.initial, .new]) { [weak self] updater, _ in
            let active = updater.sessionInProgress
            DispatchQueue.main.async { self?.updateSessionActive = active }
        }
        updateObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let canCheck = updater.canCheckForUpdates
            DispatchQueue.main.async { self?.canCheckForUpdates = canCheck }
        }
        automaticChecksObservation = updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] updater, _ in
            let enabled = updater.automaticallyChecksForUpdates
            DispatchQueue.main.async {
                guard let self, self.automaticChecks != enabled else { return }
                self.requestAutomaticChecks()
            }
        }
        requestAutomaticChecks()
        guard automaticChecks else { return false }
        enableAutomaticDownloads()
        updater.checkForUpdatesInBackground()
        return !gameRunning
    }

    private func enableAutomaticDownloads() {
        // Sparkle 2.10 stores skipped releases here. Automatic checks must reconsider them.
        for key in ["SUSkippedVersion", "SUSkippedMajorVersion", "SUSkippedMajorSubreleaseVersion"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if !updater.automaticallyDownloadsUpdates { updater.automaticallyDownloadsUpdates = true }
    }
    #endif

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshGameState()
        loadAnnouncements()
        loadGameSettings()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        launching || isGameProcessRunning() ? .terminateCancel : .terminateNow
    }

    private func startReporting(discardEarlierReports: Bool = false) {
        if let reporting {
            if !reporting.uploadsAllowed || (reporting.lowDataMode == false && !reporting.isActive) {
                reportingTask?.cancel()
                reporting.stop()
                self.reporting = nil
                reportingAvailable = false
                startupTrace = nil
                updateTrace = nil
            } else {
                if discardEarlierReports { reporting.resumeScanning() }
                return
            }
        }
        let profile = game ?? GameFiles(bundle: .main)
        let reporter = CrashReporting(data: profile.data, bundle: Bundle.main.bundleURL, defaults: preferences,
                                      discardEarlierReports: discardEarlierReports)
        reporting = reporter
        guard !reporter.disabled else { return }
        let start = Date()
        reportingTask = Task { [weak self, reporter] in
            await reporter.monitorNetwork { [weak self, weak reporter] in
                guard let self, let reporter, self.reporting === reporter else { return }
                self.lowDataMode = reporter.lowDataMode == true
                self.loadGameSettings()
                guard reporter.isActive else {
                    self.reportingAvailable = false
                    self.startupTrace = nil
                    self.updateTrace = nil
                    self.settingTraces.removeAll()
                    return
                }
                guard !self.reportingAvailable else { return }
                self.reportingAvailable = true
                if !self.handledStartup {
                    self.startupTrace = reporter.trace("launcher.start")
                    self.startupTrace?.startTimestamp = start
                }
                reporter.scan(allowPrompt: true)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        startupTrace?.finish(status: .cancelled)
        updateTrace?.finish(status: .cancelled)
        for span in settingTraces.values { span.finish(status: .cancelled) }
        reportingTask?.cancel()
        reporting?.networkTask?.cancel()
        reporting?.closeSDK()
    }

    func reportBug() {
        reporting?.reportBug()
    }

    func recordLauncherError(_ error: CrashReporting.LauncherError) {
        reporting?.recordLauncherError(error)
    }

    func handleStartup() async {
        guard !handledStartup else { return }
        handledStartup = true
        migrateSteamLoginPreference()
        do {
            if let game, try acknowledgeStartupNotices(for: game), enabled(.startOnLaunch), !isGameProcessRunning() {
                await launchGame()
                return
            }
        } catch {
            launchError = error.localizedDescription
        }
        await checkCompatibility()
    }

    private func migrateSteamLoginPreference() {
        let key = Preference.steamLogin.rawValue
        guard preferences.object(forKey: key) == nil, let game else { return }
        let file = game.data.appendingPathComponent("LuaMenu/Config/IGL_data.lua")
        guard let config = try? String(contentsOf: file, encoding: .utf8),
              let match = config.firstMatch(of: #/(?m)^\h*wantAuthenticateWithSteam\h*=\h*(true|false)\h*,?\h*$/#) else { return }
        preferences.set(match.1 == "true", forKey: key)
    }

    func launchGame(offline: Bool = false) async {
        launchError = nil
        do {
            if try await play(offline: offline), gameRunning, !enabled(.keepLauncherOpen) { closeLauncherWindow = true }
        } catch {
            recordLauncherError(.startGame)
            launchError = error.localizedDescription
        }
    }

    func consumeCloseLauncherWindow() {
        closeLauncherWindow = false
    }

    func stopGame() {
        launchError = nil
        do {
            try killGame()
        } catch {
            recordLauncherError(.stopGame)
            launchError = "Couldn’t stop Zero-K. \(error.localizedDescription)"
        }
    }

    @discardableResult
    func checkCompatibility() async -> Bool {
        guard compatibility != .checking else { return false }
        let start = Date()
        let parent = launching ? reporting?.launch?.span : nil
        let span = parent?.startChild(operation: "compatibility.check") ?? reporting?.trace("compatibility.check")
        var result = "unavailable"
        defer {
            span?.setTag(value: result, key: "outcome")
            span?.finish(status: result == "cancelled" ? .cancelled : result == "unavailable" ? .unavailable : .ok)
            reporting?.duration("compatibility.duration", since: start, outcome: result)
        }
        lastCompatibleCheck = nil
        guard let game else {
            #if ZKMACOS_PACKAGED
            compatibility = .unavailable("The bundled Zero-K engine is missing. Reinstall ZkMacOS.")
            #else
            compatibility = .unavailable("Build the local game with scripts/build-app.sh --dev, then reopen the launcher.")
            #endif
            setRecoverySchedule(active: false)
            return false
        }
        guard checksEnabled else {
            result = "bypassed"
            compatibility = .bypassed
            setRecoverySchedule(active: false)
            return true
        }
        guard let baseline = try? ZeroKCompatibility.Baseline.load(from: game.resources) else {
            compatibility = .unavailable("This build is missing its version information. Rebuild or reinstall ZkMacOS.")
            setRecoverySchedule(active: false)
            return false
        }

        let generation = compatibilityGeneration
        compatibility = .checking
        do {
            let latest: ZeroKCompatibility.Requirements
            if let fetchRequirements {
                latest = try await fetchRequirements(baseline.chobby.upstreamBase)
            } else {
                latest = try await ZeroKCompatibility.fetchRequirements(chobbyRevision: baseline.chobby.upstreamBase, span: span)
            }
            guard generation == compatibilityGeneration else { result = "cancelled"; return false }
            let mismatches = baseline.mismatches(with: latest)
            compatibility = mismatches.isEmpty ? .ready : .outdated(mismatches)
            result = mismatches.isEmpty ? "ready" : "blocked"
            if mismatches.isEmpty { lastCompatibleCheck = .now }
            else if updateChannel == .stable {
                reporting?.reportCompatibility(baseline.confirmedBlocks(latest))
            }
            setRecoverySchedule(active: !mismatches.isEmpty)
            return mismatches.isEmpty
        } catch {
            guard generation == compatibilityGeneration else { result = "cancelled"; return false }
            compatibility = .unverified
            setRecoverySchedule(active: true)
            return false
        }
    }

    var usesRecoverySchedule: Bool { recoveryTimer != nil }

    private func setRecoverySchedule(active: Bool) {
        guard active != usesRecoverySchedule else { return }
        if active {
            let timer = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.usesRecoverySchedule else { return }
                    await self.checkCompatibility()
                    #if ZKMACOS_PACKAGED
                    self.requestRecoveryUpdateCheck()
                    #endif
                }
            }
            recoveryTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            recoveryTimer?.invalidate()
            recoveryTimer = nil
        }
    }

    func play(offline: Bool = false) async throws -> Bool {
        guard startupUpdateMessage == nil, !launching, !installingUpdate, pendingInstall == nil,
              compatibility != .checking else { return false }
        refreshGameState()
        guard !gameRunning else { return false }

        launching = true
        reporting?.beginLaunch(offline: offline)
        let trace = reporting?.launch?.span
        var outcome: String? = "cancelled"
        defer {
            if let outcome { reporting?.finishLaunch(outcome) }
            launching = false
            refreshGameState()
        }
        if offline {
            guard canPlay else { return false }
        } else if lastCompatibleCheck.map({ $0.duration(to: .now) < .seconds(30) }) != true {
            guard await checkCompatibility() else {
                outcome = compatibility == .unverified ? "unverified" : "blocked"
                return false
            }
        } else {
            trace?.setData(value: true, key: "compatibility.cached")
        }
        guard let game, !installingUpdate else { return false }
        guard try acknowledgeStartupNotices(for: game) else { return false }
        outcome = "preparation"
        let preparation = trace?.startChild(operation: "files.prepare")
        do {
            try game.prepare()
            if let localWidget = try game.migrateAnnouncementWidget(), !showedAnnouncementOverrideWarning {
                showAnnouncementOverrideWarning(localWidget)
            }
            try game.migrateMapCacheLimit()
            try game.clearStreamedMaps()
            preparation?.finish(status: .ok)
        } catch {
            preparation?.finish(status: .internalError)
            throw error
        }
        outcome = "cancelled"
        if isOnBattery() { showBatteryWarning() }

        let steamLogin = !offline && enabled(.steamLogin)
        let steamStep = steamLogin && enabled(.startSteam) ? trace?.startChild(operation: "steam.start") : nil
        let steam = steamLogin && enabled(.startSteam) ? await startSteamIfNeeded() : nil
        steamStep?.setData(value: steam != nil, key: "started")
        steamStep?.finish(status: .ok)
        guard !installingUpdate else {
            closeSteamIfRequested(steam)
            return false
        }
        var launchEnvironment = [
            "ZEROK_OFFLINE": offline ? "1" : "0",
            "ZEROK_STEAM_LOGIN": steamLogin ? "1" : "0",
            "ZEROK_WAIT_FOR_STEAM": steam == nil ? "0" : "1"
        ]
        if offline, let baseline = try? ZeroKCompatibility.Baseline.load(from: game.resources) {
            launchEnvironment["ZEROK_SUPPORTED_GAME"] = baseline.chobby.supportedGameVersion
        }

        #if ZKMACOS_PACKAGED
        if updatesAvailable {
            launchEnvironment["ZEROK_UPDATE_REQUEST_ID"] = updateRequestID
            launchEnvironment["ZEROK_AUTOMATIC_UPDATE_CHECKS"] = automaticChecks ? "1" : "0"
        }
        #endif
        outcome = "process"
        reporting?.gameWillLaunch()
        let spawn = trace?.startChild(operation: "process.start")
        do {
            let (child, output) = try game.makeProcess(engineOnly: false, extraEnvironment: launchEnvironment)
            reporting?.waitForLobby()
            try game.start(child, output: output, engineOnly: false)
            spawn?.setData(value: child.executableURL == game.engine, key: "fallback")
            spawn?.finish(status: .ok)
            outcome = nil
            // Keep the warning visible for the game that actually skipped checks.
            if !offline { skipNextLaunch = false }
            process = child
            startedSteam = steam
        } catch {
            spawn?.finish(status: .internalError)
            closeSteamIfRequested(steam)
            throw error
        }
        return true
    }

    private func startSteamIfNeeded() async -> NSRunningApplication? {
        let steamID = "com.valvesoftware.steam"
        let workspace = NSWorkspace.shared
        guard NSRunningApplication.runningApplications(withBundleIdentifier: steamID).isEmpty,
              let steam = workspace.urlForApplication(withBundleIdentifier: steamID) else { return nil }
        let options = NSWorkspace.OpenConfiguration()
        options.arguments = ["-silent"]
        options.activates = false
        options.hides = true
        let requestedAt = Date()
        guard let application = try? await workspace.openApplication(at: steam, configuration: options),
              let launchedAt = application.launchDate, launchedAt >= requestedAt else { return nil }
        return application
    }

    private func closeSteamIfRequested(_ steam: NSRunningApplication?) {
        if enabled(.closeSteam), let steam, !steam.isTerminated { steam.terminate() }
    }

    private func acknowledgeStartupNotices(for game: GameFiles) throws -> Bool {
        if acknowledgedStartupNotices { return true }
        guard try game.acknowledgeStartupWarning() else { return false }
        showDiscordInviteIfNeeded()
        acknowledgedStartupNotices = true
        return true
    }

    private func showDiscordInviteIfNeeded() {
        guard !preferences.bool(forKey: Self.discordPromptSeenKey) else { return }

        let alert = NSAlert()
        alert.messageText = "ZkMacOS Discord"
        alert.informativeText = "Join the Discord server for support, feature requests, downtime alerts, update notifications, and sneak peeks."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "No thanks").keyEquivalent = "\u{1b}"
        NSApplication.shared.activate()
        let response = alert.runModal()
        preferences.set(true, forKey: Self.discordPromptSeenKey)

        if response == .alertFirstButtonReturn, let invite = URL(string: Self.discordInvite) {
            NSWorkspace.shared.open(invite)
        }
    }

    private func showBatteryWarning() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "You’re playing on battery power"
        alert.informativeText = "Zero-K can run much slower on battery power and drain your battery quickly. We strongly recommend plugging in your Mac while playing."
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate()
        alert.runModal()
    }

    private func showAnnouncementOverrideWarning(_ widget: URL) {
        showedAnnouncementOverrideWarning = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Local start message widget takes precedence"
        alert.informativeText = "This widget can override Start Messages settings. To use the launcher settings, move it out of LuaUI/Widgets.\n\n\(widget.path)"
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate()
        alert.runModal()
    }

    func killGame() throws {
        reporting?.finishLaunch("cancelled")
        defer { refreshGameState() }
        guard let game else { return }
        if let process, process.isRunning {
            try GameFiles.forceStop(process.processIdentifier)
        }
        try GameFiles.stopBundledProcesses(in: game.bundle.bundleURL)
    }

    var canCleanGameFiles: Bool {
        game != nil && !gameRunning && !launching && !installingUpdate
    }

    func openGameDataFolder() throws {
        guard let game else { return }
        try FileManager.default.createDirectory(at: game.data, withIntermediateDirectories: true)
        guard NSWorkspace.shared.open(game.data) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: game.data])
        }
    }

    func cleanGameFiles(_ action: GameFiles.MaintenanceAction) throws -> Int? {
        refreshGameState()
        guard canCleanGameFiles, let game else { return nil }
        return try game.moveToTrash(action)
    }

    func resetSettings(_ groups: Set<GameFiles.SettingsReset>) throws -> Bool {
        refreshGameState()
        guard !groups.isEmpty, canCleanGameFiles, let game,
              !groups.contains(.launcher) || canChangeChannel else { return false }
        try measure("settings.reset") { try game.resetSettings(groups) }

        if groups.contains(.launcher) {
            if showsDeveloperSettings { toggleDeveloperSettings() }
            setUpdateChannel(.stable)
            setSkipNextLaunch(false)
            for preference in Preference.allCases {
                preferences.set(preference.defaultValue, forKey: preference.rawValue)
            }
            preferences.removeObject(forKey: Self.discordPromptSeenKey)
            if updatesAvailable {
                setAutomaticChecks(Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool ?? true)
            } else {
                preferences.removeObject(forKey: "SUEnableAutomaticChecks")
            }
        }
        if groups.contains(.game) {
            UserDefaults.standard.removeObject(forKey: GameFiles.legacyMapCacheLimitKey)
            loadAnnouncements()
        }
        if groups.contains(.game) || groups.contains(.telemetry) {
            for span in settingTraces.values { span.finish(status: .cancelled) }
            settingTraces.removeAll()
            gameSettingRequests.removeAll()
            gameSettingsError = nil
            loadGameSettings()
        }
        if groups.contains(.telemetry) {
            reporting?.updateCrashMode()
            startReporting(discardEarlierReports: true)
        }
        return true
    }

    func loadAnnouncements() {
        guard let game else { return }
        do {
            let settings = try game.announcements()
            announcesInChat = settings.values[.chat] == true
            marksStartLocation = settings.values[.marker] == true
            announcementWording = settings.wording
            settingsError = nil
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func setAnnouncement(_ setting: GameFiles.Announcement, enabled: Bool) {
        guard let game, !installingUpdate else { return }
        do {
            try measure("settings.announcement") { try game.setAnnouncement(setting, enabled: enabled) }
            loadAnnouncements()
        } catch {
            settingsError = error.localizedDescription
        }
    }

    func setAnnouncementWording(_ wording: GameFiles.AnnouncementWording) {
        guard let game, !installingUpdate else { return }
        do {
            try measure("settings.wording") { try game.setAnnouncementWording(wording) }
            loadAnnouncements()
        } catch {
            settingsError = error.localizedDescription
        }
    }

    private func measure<T>(_ name: String, enabled: Bool = true, _ work: () throws -> T) rethrows -> T {
        let span = enabled ? reporting?.trace(name) : nil
        do {
            let result = try work()
            span?.finish(status: .ok)
            return result
        } catch {
            span?.finish(status: .internalError)
            throw error
        }
    }

    func loadGameSettings() {
        guard let game else { return }
        do {
            if !gameRunning && !launching && !installingUpdate { try game.migrateMapCacheLimit() }
            let values = try measure("settings.load", enabled: !gameRunning) { try game.gameSettings() }
            if values != gameValues { gameValues = values }
        } catch {
            gameSettingsError = error.localizedDescription
        }
    }

    func gameValue(_ setting: GameFiles.GameSetting) -> Double {
        gameValues[setting] ?? setting.defaultValue
    }

    func canEditGameSetting(_ setting: GameFiles.GameSetting) -> Bool {
        guard game != nil, !launching, !installingUpdate, gameSettingRequests[setting] == nil else { return false }
        if !gameRunning { return true }
        return !setting.needsRestart && (setting != .retina || gameValue(.retina) != 0)
    }

    func setGameSetting(_ setting: GameFiles.GameSetting, value: Double) {
        guard let game, setting.accepts(value) else { return }
        refreshGameState()
        guard canEditGameSetting(setting), !(gameRunning && setting == .retina && value == 0) else { return }
        gameSettingsError = nil
        if gameRunning {
            let request = UUID().uuidString
            gameSettingRequests[setting] = request
            settingTraces[setting] = reporting?.trace("settings.apply")
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("org.zerok.macos.setDisplaySetting"), object: game.displaySettingsID,
                userInfo: ["key": setting.rawValue, "value": value, "request": request], deliverImmediately: true
            )
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, gameSettingRequests[setting] == request else { return }
                gameSettingRequests[setting] = nil
                settingTraces.removeValue(forKey: setting)?.finish(status: .deadlineExceeded)
                loadGameSettings()
                gameSettingsError = "Zero-K didn’t confirm the change. Try again when it finishes loading."
            }
        } else {
            do {
                try measure("settings.save", enabled: setting != .disableTelemetry) {
                    try game.setGameSetting(setting, value: value)
                }
                loadGameSettings()
                if setting == .disableTelemetry { startReporting(discardEarlierReports: true) }
                if setting == .automaticCrashReports { reporting?.updateCrashMode() }
            } catch {
                gameSettingsError = error.localizedDescription
                recordLauncherError(.saveSettings)
            }
        }
    }

    @objc private func displaySettingApplied(_ notification: Notification) {
        guard let request = notification.userInfo?["request"] as? String,
              let entry = gameSettingRequests.first(where: { $0.value == request }) else { return }
        gameSettingRequests[entry.key] = nil
        settingTraces.removeValue(forKey: entry.key)?.finish(status: .ok)
        loadGameSettings()
        if entry.key == .automaticCrashReports { reporting?.updateCrashMode() }
    }

    @objc func checkForUpdates() {
        #if ZKMACOS_PACKAGED
        guard startupUpdateMessage == nil, updatesAvailable, updater.canCheckForUpdates else { return }
        if updater.sessionInProgress {
            updater.checkForUpdates() // Bring Sparkle’s existing window to the front.
        } else {
            prepareUpdateCheck(manual: true)
        }
        #endif
    }

    func setAutomaticChecks(_ enabled: Bool) {
        #if ZKMACOS_PACKAGED
        guard updatesAvailable else { return }
        updater.automaticallyChecksForUpdates = enabled
        if enabled { enableAutomaticDownloads() }
        requestAutomaticChecks()
        #endif
    }

    func deferInstallationUntilGameExits(_ install: @escaping () -> Void) -> Bool {
        installingUpdate = true
        guard launching || isGameProcessRunning() else { return false }
        pendingInstall = install
        startGameTimer()
        return true
    }

    private func isGameProcessRunning() -> Bool {
        if process?.isRunning == true { return true }
        return game.map { GameFiles.isRunning(in: $0.bundle.bundleURL) } ?? false
    }

    private func refreshGameState() {
        let wasRunning = gameRunning
        gameRunning = isGameProcessRunning()
        if !launching {
            let failed = process.map { !$0.isRunning && $0.terminationStatus != 0 } ?? false
            reporting?.pollLobby(running: gameRunning, failed: failed)
        }
        if gameRunning || (launching && pendingInstall != nil) {
            if gameRunning { loadGameSettings() }
            startGameTimer()
            return
        }

        if compatibility == .bypassed && checksEnabled && !installingUpdate {
            compatibility = .idle
            Task { await checkCompatibility() }
        }
        process = nil
        gameTimer?.invalidate()
        gameTimer = nil
        closeSteamIfRequested(startedSteam)
        startedSteam = nil
        if wasRunning {
            closeLauncherWindow = false
            loadAnnouncements()
            loadGameSettings()
            do {
                try game?.clearStreamedMaps()
            } catch {
                gameSettingsError = error.localizedDescription
            }
        }
        if let install = pendingInstall {
            if wasRunning { reporting?.scan() }
            pendingInstall = nil
            installingUpdate = true
            install()
        } else if wasRunning {
            if enabled(.closeOnGameExit) {
                let quit: @MainActor @Sendable () -> Void = { [weak self] in
                    guard let self, self.enabled(.closeOnGameExit), !self.launching, !self.installingUpdate,
                          !self.isGameProcessRunning() else { return }
                    self.terminateLauncher()
                }
                if let reporting { reporting.scan(completion: quit) }
                else { DispatchQueue.main.async(execute: quit) }
            } else {
                reporting?.scan()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    self?.reporting?.scan(allowPrompt: true)
                }
            }
        }
    }

    private func startGameTimer() {
        guard gameTimer == nil else { return }
        gameTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshGameState()
                self?.reporting?.pollManualRequest()
            }
        }
    }
}

#if ZKMACOS_PACKAGED
extension GraphicalLauncher: SPUUpdaterDelegate {
    private func requestRecoveryUpdateCheck() {
        guard usesRecoverySchedule, updatesAvailable, automaticChecks, !updater.sessionInProgress,
              updater.lastUpdateCheckDate.map({ Date().timeIntervalSince($0) >= 5 * 60 }) ?? true else { return }
        prepareUpdateCheck(manual: false)
    }

    private func cancelDiscovery() {
        prefetch?.cancel()
        feeds.reset()
        discoveringUpdate = false
    }

    private func prepareUpdateCheck(manual: Bool) {
        guard !discoveringUpdate else { return }
        prefetch?.cancel()
        discoveringUpdate = updateChannel == .preRelease
        feeds.prepare(updateChannel) { [weak self] in
            guard let self else { return }
            self.discoveringUpdate = false
            if manual {
                if self.updater.canCheckForUpdates { self.updater.checkForUpdates() }
            } else if self.usesRecoverySchedule && self.automaticChecks && !self.updater.sessionInProgress {
                self.updater.checkForUpdatesInBackground()
            }
        }
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        if updateTrace == nil { updateTrace = reporting?.trace("updates.check") }
        return (updateChannel == .stable ? UpdateChannel.stableFeed : feeds.url).absoluteString
    }

    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        scheduledCheck = Date().addingTimeInterval(delay)
        scheduleDiscovery()
    }

    func updaterWillNotScheduleUpdateCheck(_ updater: SPUUpdater) {
        scheduledCheck = nil
        prefetch?.cancel()
    }

    // Let Sparkle own the timer. An overdue check (e.g. waking from sleep)
    // safely uses Stable if a fresh comparison isn't available in time.
    private func scheduleDiscovery() {
        prefetch?.cancel()
        guard updateChannel == .preRelease, let scheduledCheck else { return }
        let delay = max(0, scheduledCheck.timeIntervalSinceNow - 15)
        prefetch = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.automaticChecks, !self.discoveringUpdate,
                  !self.updater.sessionInProgress else { return }
            self.feeds.prepare(self.updateChannel) {}
        }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        if startupUpdateMessage != nil { startupUpdateMessage = "Downloading update…" }
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        if startupUpdateMessage != nil { startupUpdateMessage = "Preparing update…" }
    }

    @objc private func toggleAutomaticChecks() {
        setAutomaticChecks(!automaticChecks)
    }

    @objc private func requestAutomaticChecks() {
        automaticChecks = updater.automaticallyChecksForUpdates
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("org.zerok.macos.automaticChecksChanged"), object: updateRequestID,
            userInfo: ["enabled": automaticChecks], deliverImmediately: true)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        if deferInstallationUntilGameExits(install) {
            if startupUpdateMessage != nil { finishStartingLauncher() }
        } else {
            if startupUpdateMessage != nil { startupUpdateMessage = "Installing update…" }
            install()
        }
        return true
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard deferInstallationUntilGameExits(installHandler) else {
            if startupUpdateMessage != nil { startupUpdateMessage = "Installing update…" }
            return false
        }
        if startupUpdateMessage != nil { finishStartingLauncher() }
        guard !updater.automaticallyChecksForUpdates else { return true }
        DispatchQueue.main.async { [weak self] in
            guard self?.pendingInstall != nil else { return }
            let alert = NSAlert()
            alert.messageText = "Update ready to install"
            alert.informativeText = "Quit the game when you have finished playing. The update will then install and the launcher will reopen."
            alert.addButton(withTitle: "OK")
            NSApplication.shared.activate()
            alert.runModal()
        }
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        updateTrace?.finish(status: error == nil ? .ok : .unavailable)
        updateTrace = nil
        if error != nil, pendingInstall == nil { installingUpdate = false }
        if startupUpdateMessage != nil { finishStartingLauncher() }
    }
}

private final class LauncherUpdateDriver: SPUStandardUserDriver {
    var automaticUpdatesEnabled: () -> Bool = { false }
    private var acceptedAutomatically = false

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        acceptedAutomatically = automaticUpdatesEnabled() && !appcastItem.isInformationOnlyUpdate &&
            appcastItem.signingValidationStatus != .failed
        guard acceptedAutomatically else {
            super.showUpdateFound(with: appcastItem, state: state, reply: reply)
            return
        }

        super.dismissUpdateInstallation()
        reply(.install)
    }

    override func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if !acceptedAutomatically { super.showDownloadInitiated(cancellation: cancellation) }
    }

    override func showDownloadDidStartExtractingUpdate() {
        if !acceptedAutomatically { super.showDownloadDidStartExtractingUpdate() }
    }

    override func showReadyToInstallAndRelaunch() async -> SPUUserUpdateChoice {
        if acceptedAutomatically { return .install }
        return await super.showReadyToInstallAndRelaunch()
    }
}
#endif
