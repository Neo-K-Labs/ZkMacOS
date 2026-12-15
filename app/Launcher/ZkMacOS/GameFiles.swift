import AppKit
import CryptoKit
import Darwin
import Foundation

struct GameFiles {
    static let enginePath = "Helpers/Spring.app/Contents/MacOS/spring"

    let bundle: Bundle
    let resources: URL
    let engine: URL
    let data: URL

    init(bundle: Bundle, defaultData: URL? = nil) {
        self.bundle = bundle
        resources = bundle.bundleURL.appendingPathComponent("Contents/Resources")
        engine = bundle.bundleURL.appendingPathComponent("Contents/" + Self.enginePath)
        data = ProcessInfo.processInfo.environment["ZKMACOS_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? defaultData
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Zero-K")
    }

    static func locate() -> GameFiles? {
        let bundled = GameFiles(bundle: .main)
        if FileManager.default.isExecutableFile(atPath: bundled.engine.path) { return bundled }
        #if !ZKMACOS_PACKAGED || UPDATE_CHECK_TESTS
        // Resolve the checkout from the source file because Xcode runs from DerivedData.
        let checkout = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let development = checkout.appendingPathComponent("build/launcher-dev")
        let path = ProcessInfo.processInfo.environment["ZKMACOS_PAYLOAD_APP"]
            ?? development.appendingPathComponent("Zero-K.app").path
        if let bundle = Bundle(path: path) {
            let localGame = GameFiles(bundle: bundle, defaultData: development.appendingPathComponent("data"))
            if FileManager.default.isExecutableFile(atPath: localGame.engine.path) { return localGame }
        }
        #endif
        return nil
    }

    func prepare() throws {
        let files = FileManager.default
        try files.createDirectory(at: data, withIntermediateDirectories: true)
        let defaults = resources.appendingPathComponent("defaults").resolvingSymlinksInPath()
        if let entries = files.enumerator(at: defaults, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in entries {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let relative = String(file.path.dropFirst(defaults.path.count + 1))
                let destination = data.appendingPathComponent(relative)
                if files.fileExists(atPath: destination.path) { continue }
                try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: file, to: destination)
            }
        }
        let fpsLimit = GameSetting.fpsLimit
        if try Self.configValues(at: config)[fpsLimit.rawValue] == nil {
            try writeConfigValue(fpsLimit.rawValue, value: String(Int(fpsLimit.defaultValue)))
        }
    }

    // Returns the path of a local override that needs the player's attention.
    func migrateAnnouncementWidget() throws -> URL? {
        let path = "LuaUI/Widgets/gui_macos_announcement.lua"
        let files = FileManager.default
        guard files.fileExists(atPath: resources.appendingPathComponent("data/" + path).path) else { return nil }

        let local = data.appendingPathComponent(path)
        let attributes: URLResourceValues
        do {
            attributes = try local.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              try dataDirectory("LuaUI", "Widgets") != nil else { return local }

        // These shipped versions read the old engine settings and ignore the launcher.
        let digest = SHA256.hash(data: try Data(contentsOf: local)).map { String(format: "%02x", $0) }.joined()
        guard digest == "5e05c618ec11f4af940cf6220b73fdaa3bc863c752defddb115a4216d08adf8c" ||
              digest == "3f5d5a5cf46681a16406e768f9e303ead0289d3446f92e64be1fcefa66f7cead" else { return local }

        let backup = data.appendingPathComponent("migration-backup")
        try files.createDirectory(at: backup, withIntermediateDirectories: true)
        guard try dataDirectory("migration-backup") != nil else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: backup])
        }
        let filename = "gui_macos_announcement-\(UUID().uuidString).lua"
        try files.moveItem(at: local, to: backup.appendingPathComponent(filename))
        return nil
    }

    var engineArguments: [String] {
        ["--isolation-dir", data.path, "--write-dir", data.path, "--config", config.path]
    }

    func makeProcess(engineOnly: Bool, extraEnvironment: [String: String] = [:]) throws -> (Process, FileHandle) {
        let logs = data.appendingPathComponent("log")
        let files = FileManager.default
        try files.createDirectory(at: logs, withIntermediateDirectories: true)

        let resourceData = resources.appendingPathComponent("data").path
        var environment = ProcessInfo.processInfo.environment
        environment["ZEROK_DATA_DIR"] = data.path
        environment["ZEROK_RESOURCE_DIR"] = resourceData
        environment["ZEROK_ENGINE_PATH"] = engine.path
        environment["ZEROK_CHOBBY_NAME"] = "Chobby macos-source"
        environment["ZEROK_FAST_CDN"] = try gameSettings()[.fastCDN] == 1 ? "1" : "0"
        environment["SPRING_DATADIR"] = data.path + ":" + resourceData
        environment["SPRING_WRITEDIR"] = data.path
        environment["SPRING_ISOLATED"] = data.path
        environment["FONTCONFIG_FILE"] = resources.appendingPathComponent("fontconfig.conf").path
        environment["XDG_CACHE_HOME"] = data.appendingPathComponent("cache").path
        environment["SteamAppId"] = "334920"
        environment["SteamGameId"] = "334920"
        environment["ZEROK_DISPLAY_SETTINGS_ID"] = displaySettingsID
        environment.merge(extraEnvironment) { _, value in value }

        let process = Process()
        process.currentDirectoryURL = data
        process.environment = environment
        let logFile = logs.appendingPathComponent(engineOnly ? "engine-launch.log" : "launcher.log")
        files.createFile(atPath: logFile.path, contents: nil)
        let output = try FileHandle(forWritingTo: logFile)
        process.standardOutput = output
        process.standardError = output
        process.executableURL = engineOnly ? engine : resources.appendingPathComponent("client/Zero-K-Helper")
        return (process, output)
    }

    func start(_ process: Process, output: FileHandle, engineOnly: Bool) throws {
        do {
            try process.run()
        } catch where !engineOnly {
            try output.write(contentsOf: Data("Steam helper unavailable; using native account/offline lobby.\n".utf8))
            process.executableURL = engine
            process.arguments = engineArguments + ["--menu", "Chobby macos-source"]
            try process.run()
        }
    }

    func acknowledgeStartupWarning() throws -> Bool {
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return true }
        let acknowledgments = startupAcknowledgments
        var versions = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: acknowledgments))) ?? []
        if versions.contains(version) { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "⚠️ READ BEFORE PLAYING ⚠️"
        alert.informativeText = """
        ZkMacOS is unstable and experimental. Please heed the following warnings:

        1. DO NOT report ZkMacOS bugs to the official Zero-K developers. Report bugs via the button in the Telemetry settings menu, or via the Discord Server.

        2. ZkMacOS is a third-party client, not endorsed or officially supported by the Zero-K developers.

        3. This experimental port is not thoroughly tested. Expect bugs and crashes. Play ranked at your own risk: you accept responsibility for any resulting loss or Elo change.
        """
        let link = NSTextField(labelWithAttributedString: NSAttributedString(
            string: "Report ZkMacOS issues on GitHub",
            attributes: [.link: URL(string: "https://github.com/Neo-K-Labs/ZkMacOS/issues")!]
        ))
        link.isSelectable = true
        link.allowsEditingTextAttributes = true
        link.sizeToFit()
        alert.accessoryView = link
        alert.addButton(withTitle: "I Understand")
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        versions.append(version)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try JSONEncoder().encode(versions).write(to: acknowledgments, options: .atomic)
        return true
    }

    enum Announcement: String, CaseIterable {
        case chat = "MacAnnounceChat"
        case marker = "MacAnnounceMarker"

        var defaultValue: Int { self == .marker ? 1 : 0 }
    }

    enum AnnouncementWording: Int {
        case macOS, zkMacOS, laptop
    }

    enum GameSetting: String, CaseIterable {
        case gpuSharing = "MacGPUSharing"
        case displayLink = "MacDisplayLink"
        case hdr = "MacHDR"
        case notch = "MacNotchFullscreen"
        case retina = "MacRetinaMode"
        case metalFX = "MacMetalFXSpatial"
        case fpsLimit = "MacFPSLimit"
        case trackpad = "MacTrackpadEnabled"
        case threeFingerTilt = "MacTrackpadThreeFingerTilt"
        case reversePan = "MacTrackpadInvertPan"
        case cameraMomentum = "MacTrackpadMomentum"
        case panSpeed = "MacTrackpadPanSpeed"
        case zoomSpeed = "MacTrackpadZoomSpeed"
        case tiltSpeed = "MacTrackpadTiltSpeed"
        case streamMaps = "MacStreamMaps"
        case fastCDN = "MacFastCDN"
        case mapCacheMiB = "MacMapCacheMiB"
        case mapCacheDays = "MacMapCacheDays"
        case disableTelemetry = "MacDisableAllTelemetry"
        case automaticCrashReports = "MacAutomaticCrashReporting"
        case automaticErrorReports = "MacAutomaticErrorReporting"
        case reportReplay = "MacReportReplay"
        case reportLogs = "MacReportLogs"
        case reportScreenshot = "MacReportScreenshot"
        case reportConfiguration = "MacReportConfiguration"

        var defaultValue: Double {
            switch self {
            case .fpsLimit: 60
            case .mapCacheMiB: 10 * 1024
            case .mapCacheDays: 90
            case .retina, .trackpad, .fastCDN, .automaticCrashReports: 1
            default: isSensitivity ? 1 : 0
            }
        }

        var needsRestart: Bool { self == .notch || self == .fastCDN || self == .disableTelemetry }

        var isSensitivity: Bool {
            self == .panSpeed || self == .zoomSpeed || self == .tiltSpeed
        }

        func accepts(_ value: Double) -> Bool {
            switch self {
            case .fpsLimit: [-1, 0, 30, 60, 120].contains(value)
            case .retina: [0, 1, 2].contains(value)
            case .panSpeed, .zoomSpeed, .tiltSpeed: (0.05...10).contains(value)
            case .mapCacheMiB, .mapCacheDays: (0...Double(Int32.max)).contains(value) && value.rounded() == value
            default: value == 0 || value == 1
            }
        }
    }

    var displaySettingsID: String { data.resolvingSymlinksInPath().standardizedFileURL.path }

    func gameSettings() throws -> [GameSetting: Double] {
        let values = try Self.configValues(at: config)
        return Dictionary(uniqueKeysWithValues: GameSetting.allCases.map { setting in
            let value = values[setting.rawValue].flatMap(Double.init) ?? setting.defaultValue
            return (setting, setting.accepts(value) ? value : setting.defaultValue)
        })
    }

    func setGameSetting(_ setting: GameSetting, value: Double) throws {
        try setConfigValue(setting.rawValue, value: setting.isSensitivity ? String(value) : String(Int(value)))
    }

    private var config: URL { data.appendingPathComponent("springsettings.cfg") }
    private var announcementConfig: URL { data.appendingPathComponent("macos-start-messages.cfg") }
    private var startupAcknowledgments: URL { data.appendingPathComponent("startup-warning-versions.json") }
    private let announcementWordingKey = "MacAnnounceWording"
    static let legacyMapCacheLimitKey = "maximumMapCacheSizeMiB"

    func migrateMapCacheLimit() throws {
        let defaults = UserDefaults.standard
        let key = Self.legacyMapCacheLimitKey
        guard let saved = defaults.object(forKey: key) as? Int else { return }
        if GameSetting.mapCacheMiB.accepts(Double(saved)),
           try Self.configValues(at: config)[GameSetting.mapCacheMiB.rawValue] == nil {
            try setGameSetting(.mapCacheMiB, value: Double(saved))
        }
        defaults.removeObject(forKey: key)
    }

    func clearStreamedMaps() throws {
        guard try gameSettings()[.streamMaps] == 1 else { return }
        guard let folder = try? dataDirectory("cache", "downloaded-maps", "maps") else { return }
        for file in try archives(in: folder) {
            try FileManager.default.removeItem(at: file)
        }
    }

    enum MaintenanceAction {
        case clearMapCache
        case deleteGameFiles
    }

    enum SettingsReset {
        case launcher, game, lobby, telemetry
    }

    func resetSettings(
        _ groups: Set<SettingsReset>,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        var targets: [URL] = []
        if groups.contains(.launcher) { targets.append(startupAcknowledgments) }
        if groups.contains(.game) {
            targets += [announcementConfig, data.appendingPathComponent("uikeys.txt"), data.appendingPathComponent("lups.cfg")]
            if let folder = try dataDirectory("LuaUI", "Config") {
                targets += ["ZK_data.lua", "ZK_order.lua", "ZK_known.lua"].map { folder.appendingPathComponent($0) }
            }
        }
        if groups.contains(.lobby) {
            targets.append(data.appendingPathComponent("chobby_config.json"))
            if let folder = try dataDirectory("LuaMenu", "Config") {
                targets += ["IGL_data.lua", "IGL_order.lua", "IGL_known.lua"].map { folder.appendingPathComponent($0) }
            }
        }
        let existingTargets = try targets.filter { try resettableFile($0) }
        let resetsGame = groups.contains(.game)
        let resetsTelemetry = groups.contains(.telemetry)
        var engineConfig: String?
        if resetsGame || resetsTelemetry {
            let hasConfig = try resettableFile(config)
            if resetsGame || hasConfig {
                engineConfig = try engineSettingsAfterReset(game: resetsGame, telemetry: resetsTelemetry)
            }
        }

        for file in existingTargets { try trash(file) }
        if let engineConfig {
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            try engineConfig.write(to: config, atomically: true, encoding: .utf8)
        }
    }

    private func resettableFile(_ file: URL) throws -> Bool {
        do {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: file])
            }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private func engineSettingsAfterReset(game: Bool, telemetry: Bool) throws -> String {
        let telemetryKeys: Set<GameSetting> = [
            .disableTelemetry, .automaticCrashReports, .automaticErrorReports,
            .reportReplay, .reportLogs, .reportScreenshot, .reportConfiguration
        ]
        func isTelemetryLine(_ line: String) -> Bool {
            guard let equals = line.firstIndex(of: "="),
                  let setting = GameSetting(rawValue: line[..<equals].trimmingCharacters(in: .whitespaces)) else { return false }
            return telemetryKeys.contains(setting)
        }

        let current = try Self.configText(at: config).components(separatedBy: "\n")
        let defaults = try Self.configText(at: resources.appendingPathComponent("defaults/springsettings.cfg"))
            .components(separatedBy: "\n")
        let gameLines = (game ? defaults : current).filter { !isTelemetryLine($0) }
        let telemetryLines = (telemetry ? defaults : current).filter { isTelemetryLine($0) }
        var contents = gameLines.joined(separator: "\n")
        if !telemetryLines.isEmpty {
            if !contents.isEmpty && !contents.hasSuffix("\n") { contents.append("\n") }
            contents += telemetryLines.joined(separator: "\n") + "\n"
        }

        return contents
    }

    func moveToTrash(
        _ action: MaintenanceAction,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> Int {
        var targets: [URL] = []
        if let cache = try dataDirectory("cache", "downloaded-maps") {
            targets.append(cache)
        }
        if action == .deleteGameFiles {
            if let games = try dataDirectory("games") {
                targets += try archives(in: games)
            }
            for name in ["packages", "pool", "rapid"] {
                if let folder = try dataDirectory(name) { targets.append(folder) }
            }
        }
        for target in targets { try trash(target) }
        return targets.count
    }

    private func dataDirectory(_ components: String...) throws -> URL? {
        var folder = data
        for component in components {
            folder.appendPathComponent(component)
            do {
                let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { return nil }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return nil
            }
        }
        return folder
    }

    private func archives(in folder: URL) throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)).filter { file in
            let values = try file.resourceValues(forKeys: keys)
            return values.isRegularFile == true && values.isSymbolicLink != true &&
                ["sd7", "sdz"].contains(file.pathExtension.lowercased())
        }
    }

    func announcements() throws -> (values: [Announcement: Bool], wording: AnnouncementWording) {
        let settings = Announcement.allCases
        let saved = try Self.configValues(at: announcementConfig)
        let needsLegacy = settings.contains { saved[$0.rawValue] == nil }
        let legacy = needsLegacy ? try Self.configValues(at: config) : [:]
        let values = Dictionary(uniqueKeysWithValues: settings.map { setting in
            let value = (saved[setting.rawValue] ?? legacy[setting.rawValue]).flatMap(Int.init) ?? setting.defaultValue
            return (setting, value == 1)
        })
        let wording = saved[announcementWordingKey].flatMap(Int.init).flatMap(AnnouncementWording.init(rawValue:))
        return (values, wording ?? .macOS)
    }

    func setAnnouncement(_ setting: Announcement, enabled: Bool) throws {
        var settings = try announcements()
        settings.values[setting] = enabled
        try saveAnnouncements(settings.values, wording: settings.wording)
    }

    func setAnnouncementWording(_ wording: AnnouncementWording) throws {
        try saveAnnouncements(announcements().values, wording: wording)
    }

    private func saveAnnouncements(_ values: [Announcement: Bool], wording: AnnouncementWording) throws {
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        // The LuaUI widget reads this file at game start. The engine can safely
        // rewrite springsettings.cfg without touching the launcher's preferences.
        let contents = Announcement.allCases.map { key in
            "\(key.rawValue) = \(values[key] == true ? 1 : 0)\n"
        }.joined() + "\(announcementWordingKey) = \(wording.rawValue)\n"
        try contents.write(to: announcementConfig, atomically: true, encoding: .utf8)
    }

    nonisolated static func configValues(at fileURL: URL) throws -> [String: String] {
        var values: [String: String] = [:]
        for line in try configText(at: fileURL).split(separator: "\n") {
            let fields = line.split(separator: "=", maxSplits: 1)
            guard fields.count == 2 else { continue }
            values[fields[0].trimmingCharacters(in: .whitespaces)] = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return values
    }

    private func setConfigValue(_ key: String, value: String) throws {
        try prepare()
        try writeConfigValue(key, value: value)
    }

    private func writeConfigValue(_ key: String, value: String) throws {
        var contents = try Self.configText(at: config).components(separatedBy: "\n").filter { line in
            line.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) != key
        }.joined(separator: "\n")
        if !contents.isEmpty, !contents.hasSuffix("\n") { contents.append("\n") }
        contents += "\(key) = \(value)\n"
        try contents.write(to: config, atomically: true, encoding: .utf8)
    }

    nonisolated private static func configText(at fileURL: URL) throws -> String {
        do {
            let file = try FileHandle(forReadingFrom: fileURL)
            defer { try? file.close() }
            // Recoil rewrites this file in place with a POSIX write lock.
            var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_RDLCK), l_whence: Int16(SEEK_SET))
            while fcntl(file.fileDescriptor, F_SETLKW, &lock) == -1 {
                if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            guard let contents = String(data: try file.readToEnd() ?? Data(), encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return contents
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ""
        }
    }

    static func isRunning(in bundle: URL) -> Bool {
        // If discovery fails, assume a game could still be running.
        (try? runningProcessIDs(in: bundle).isEmpty == false) ?? true
    }

    static func forceStop(_ pid: pid_t) throws {
        if Darwin.kill(pid, SIGKILL) == -1 && errno != ESRCH {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func stopBundledProcesses(in bundle: URL) throws {
        let contents = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents").path
        for pid in try runningProcessIDs(in: bundle) {
            // Recheck the executable before signaling a PID from the process list.
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
                  isGameCommand(String(cString: path), contents: contents) else { continue }
            try forceStop(pid)
        }
    }

    private static func runningProcessIDs(in bundle: URL) throws -> [pid_t] {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/bin/ps")
        probe.arguments = ["-ww", "-axo", "pid=,comm="]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try probe.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        guard probe.terminationStatus == 0,
              let processes = String(data: output, encoding: .utf8) else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Couldn’t read the running process list."
            ])
        }
        return gameProcessIDs(processes: processes, bundle: bundle)
    }

    static func gameProcessIDs(processes: String, bundle: URL) -> [pid_t] {
        let contents = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents").path
        var clients: [pid_t] = []
        var engines: [pid_t] = []
        for line in processes.split(separator: "\n") {
            let fields = line.trimmingCharacters(in: .whitespaces)
                .split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard fields.count == 2, let pid = pid_t(fields[0]), pid > 0 else { continue }
            let command = fields[1].trimmingCharacters(in: .whitespaces)
            guard isGameCommand(command, contents: contents) else { continue }
            if command == contents + "/" + enginePath {
                engines.append(pid)
            } else {
                clients.append(pid)
            }
        }
        // Stop helpers before the engines they launch.
        return clients + engines
    }

    private static func isGameCommand(_ command: String, contents: String) -> Bool {
        command == contents + "/" + enginePath || command.hasPrefix(contents + "/Resources/client/")
    }
}
