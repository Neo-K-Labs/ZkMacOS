import AppKit
import Foundation
import os
@preconcurrency import Sentry

// Spring is a separate process. Keep its Apple report classifier and review flow local.
nonisolated final class CrashReporting: @unchecked Sendable {
    #if ZKMACOS_RELEASE_REPORTING
    static let releaseBuild = true
    #else
    static let releaseBuild = false
    #endif
    #if CRASH_REPORT_TESTS
    static let dsn = "https://test@localhost.invalid/1"
    #else
    static let dsn = "https://98da4a770fee05a7a1aa6502e809ba60@o4507833886834688.ingest.us.sentry.io/4512337894899712"
    #endif
    let data: URL
    let bundle: URL
    let defaults: UserDefaults
    let disabled: Bool
    let queue = DispatchQueue(label: "org.zerok.macos.reports", qos: .utility)
    let configuration: URLSessionConfiguration
    @MainActor var nativeHandlerInstalled = false
    @MainActor var session: URLSession?
    @MainActor var uploads: UploadGate?
    @MainActor var networkTask: Task<Void, Never>?
    @MainActor var lowDataMode: Bool?
    @MainActor var networkGeneration = 0
    let cache: URL
    let reportLimit = OSAllocatedUnfairLock()
    let active = OSAllocatedUnfairLock(initialState: false)
    @MainActor var launch: Launch?
    let launchTrace = OSAllocatedUnfairLock<(any Sentry.Span)?>(initialState: nil)
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let prompts = DispatchGroup()
    private var logOffsets: [String: UInt64] = [:]
    private var logsSince: Date?
    private var previousLogs: [String: Data] = [:]
    private var previousLogDates: [String: Date] = [:]
    private let launchedAt = Date()
    @MainActor private var manualReportOpen = false
    private static let logs = ["infolog.txt", "log/launcher.log", "log/engine-launch.log"]

    init(data: URL, bundle: URL = Bundle.main.bundleURL, defaults: UserDefaults = .standard,
         configuration: URLSessionConfiguration = .ephemeral, discardEarlierReports: Bool = false) {
        self.data = data
        #if CRASH_REPORT_TESTS
        cache = data.appendingPathComponent("sdk-cache")
        #else
        cache = URL.cachesDirectory.appendingPathComponent("org.zerok.macos/telemetry")
        #endif
        self.bundle = bundle
        self.defaults = defaults
        let optedOut = Self.configuration(data: data, key: "MacDisableAllTelemetry")
        disabled = !Self.releaseBuild || optedOut
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        configuration.httpShouldSetCookies = false
        configuration.allowsConstrainedNetworkAccess = false
        self.configuration = configuration
        if discardEarlierReports || disabled || !defaults.bool(forKey: "MacOSLastBuildWasRelease") ||
            defaults.object(forKey: "MacOSReportsSince") == nil {
            defaults.set(Date(), forKey: "MacOSReportsSince")
        }
        if disabled { defaults.set(false, forKey: "MacOSLastBuildWasRelease") }
        baselineLogs()
        for name in ["macos-report-screenshot", "macos-report-configuration"] {
            try? FileManager.default.removeItem(at: data.appendingPathComponent(name))
        }
        if optedOut {
            if Self.releaseBuild { discardCache() }
            for name in ["macos-report-game.json", "macos-report-lobby.json", "macos-report-game.json.tmp", "macos-report-lobby.json.tmp"] {
                try? FileManager.default.removeItem(at: data.appendingPathComponent(name))
            }
        }
        if !disabled {
            for name in Self.logs {
                let file = data.appendingPathComponent(name)
                if let bytes = boundedFile(file) {
                    previousLogs[name] = bytes
                    previousLogDates[name] = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                }
            }
        }
    }

    private func baselineLogs() {
        for name in Self.logs {
            let attributes = try? FileManager.default.attributesOfItem(atPath: data.appendingPathComponent(name).path)
            logOffsets[name] = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        }
    }

    func automatic(_ key: String) -> Bool {
        uploadsAllowed && Self.configuration(data: data, key: key)
    }

    var uploadsAllowed: Bool {
        !disabled && !stopped.withLock({ $0 }) && !Self.configuration(data: data, key: "MacDisableAllTelemetry")
    }

    static func configuration(data: URL, key: String) -> Bool {
        guard let values = try? GameFiles.configValues(at: data.appendingPathComponent("springsettings.cfg")) else {
            return key == "MacDisableAllTelemetry"
        }
        if let value = values[key] { return key == "MacDisableAllTelemetry" ? value != "0" : value == "1" }
        return key == "MacAutomaticCrashReporting" || key == "MacAutomaticErrorReporting"
    }

    @MainActor func stop() {
        stopped.withLock { $0 = true }
        networkTask?.cancel()
        pause()
        discardCache()
    }

    func resumeScanning() {
        let now = Date()
        defaults.set(now, forKey: "MacOSReportsSince")
        queue.async { [self] in
            logsSince = now
            baselineLogs()
            previousLogs.removeAll()
            previousLogDates.removeAll()
        }
    }

    func gameWillLaunch() {
        let starting = Date()
        queue.async { [self] in
            logsSince = starting
            logOffsets.removeAll()
        }
    }

    enum LauncherError: String {
        case startGame = "Launcher couldn't start Zero-K"
        case stopGame = "Launcher couldn't stop Zero-K"
        case saveSettings = "Launcher couldn't save game preferences"
    }

    func recordLauncherError(_ error: LauncherError) {
        queue.async { [self] in
            guard isActive, automatic("MacAutomaticErrorReporting") else { return }
            send(Self.errorEvent(error.rawValue, source: "launcher"),
                 key: "launcher-error:" + error.rawValue + ":" + Self.buildNumber, selection: [])
        }
    }

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
    }

    private func prompt(_ event: Event, key: String) {
        guard isActive else { return }
        prompts.enter()
        DispatchQueue.main.async { [self] in
            compose(event: event, key: key, crash: true) { [self] in prompts.leave() }
        }
    }

    static let knownErrors = [
        "[MacEGLBridge] could not load Mesa libEGL",
        "[MacEGLBridge] eglCreatePbufferSurface",
        "[MacEGLBridge] SDL_CreateRenderer failed",
        "[MacRetina] could not create scene framebuffer",
        "[MacEGLBridge] eglGetPlatformDisplayEXT(surfaceless) failed",
        "[MacEGLBridge] eglInitialize failed",
        "[MacEGLBridge] eglChooseConfig failed",
        "[MacEGLBridge] eglMakeCurrent failed",
        "[MacEGLBridge] could not enable required VSync",
        "[MacEGLBridge] could not set VSync"
    ]

    static func logErrors(_ text: String) -> [String] {
        // Return constants, never the original line (which may contain user paths).
        var errors = knownErrors.filter { text.contains($0) }
        let widgets = ["gui_macos_display.lua", "gui_macos_trackpad.lua", "gui_macos_announcement.lua", "gui_macos_reporting.lua"]
        for line in text.split(separator: "\n") where line.contains("Error in ") || line.contains("Lua error:") {
            for widget in widgets where line.contains("/" + widget) {
                let error = "macOS widget error: " + widget
                if !errors.contains(error) { errors.append(error) }
            }
        }
        return errors
    }

    static func gameVersion(_ text: String) -> String? {
        guard let range = text.range(of: #"Zero-K v[0-9]+(?:\.[0-9]+){1,5}"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    static func crashEvent(_ bytes: Data, bundle: URL) -> Event? {
        guard let text = String(data: bytes, encoding: .utf8), let newline = text.firstIndex(of: "\n"),
              let header = try? JSONSerialization.jsonObject(with: Data(text[..<newline].utf8)) as? [String: Any],
              header["bug_type"] as? String == "309",
              let report = try? JSONSerialization.jsonObject(with: Data(text[text.index(after: newline)...].utf8)) as? [String: Any],
              let path = report["procPath"] as? String,
              let images = report["usedImages"] as? [[String: Any]],
              let threads = report["threads"] as? [[String: Any]],
              let fault = report["faultingThread"] as? Int, threads.indices.contains(fault),
              let frames = threads[fault]["frames"] as? [[String: Any]] else { return nil }
        let contents = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents").path + "/"
        guard path == contents + GameFiles.enginePath || path == contents + "MacOS/Zero-K" else { return nil }
        // The first non-system frame must implicate our launcher, macOS bridge,
        // or bundled translation stack. A Mac frame farther down is not evidence.
        let candidate = frames.prefix(12).first { frame in
            guard let index = frame["imageIndex"] as? Int, images.indices.contains(index),
                  let imagePath = images[index]["path"] as? String else { return true }
            return !imagePath.hasPrefix("/usr/lib/") && !imagePath.hasPrefix("/System/")
        }
        guard let candidate, let index = candidate["imageIndex"] as? Int, images.indices.contains(index),
              let imagePath = images[index]["path"] as? String, imagePath.hasPrefix(contents) else { return nil }
        let name = URL(fileURLWithPath: imagePath).lastPathComponent
        let symbol = candidate["symbol"] as? String ?? ""
        let ownSymbols = ["MacEGLBridge::", "MacMetalFX::", "MacDisplayLink::", "MacHDR::"]
        let translation = name == "libEGL.1.dylib" || name == "libvulkan_kosmickrisp.dylib"
            || (name.hasPrefix("libgallium-") && name.hasSuffix(".dylib"))
        guard translation || (name == "Zero-K" && path == contents + "MacOS/Zero-K")
            || (name == "spring" && ownSymbols.contains(where: symbol.hasPrefix)) else { return nil }

        var stack: [Frame] = []
        var debug: [DebugMeta] = []
        for frame in frames.prefix(64) {
            guard let i = frame["imageIndex"] as? Int, images.indices.contains(i),
                  let base = images[i]["base"] as? UInt64, let offset = frame["imageOffset"] as? UInt64,
                  offset <= UInt64.max - base, let imagePath = images[i]["path"] as? String,
                  imagePath.hasPrefix(contents) || imagePath.hasPrefix("/System/") || imagePath.hasPrefix("/usr/lib/") else { continue }
            let file = URL(fileURLWithPath: imagePath).lastPathComponent
            let entry = Frame()
            entry.instructionAddress = String(format: "0x%llx", base + offset)
            entry.imageAddress = String(format: "0x%llx", base)
            entry.package = file
            entry.inApp = NSNumber(value: imagePath.hasPrefix(contents))
            if let function = frame["symbol"] as? String { entry.function = String(function.prefix(512)) }
            stack.append(entry)
            if let uuid = images[i]["uuid"] as? String, UUID(uuidString: uuid) != nil,
               !debug.contains(where: { $0.debugID == uuid }) {
                let image = DebugMeta()
                image.type = "macho"
                image.debugID = uuid
                image.codeFile = file
                image.imageAddress = entry.imageAddress
                image.imageSize = images[i]["size"] as? NSNumber
                debug.append(image)
            }
        }
        guard !stack.isEmpty else { return nil }
        let result = Event(level: .fatal)
        let exception = Exception(value: "Crash in " + name, type: "MacOSPortCrash")
        exception.mechanism = Mechanism(type: "macos_crash_report")
        exception.mechanism?.handled = false
        exception.stacktrace = SentryStacktrace(frames: Array(stack.reversed()), registers: [:])
        result.exceptions = [exception]
        result.debugMeta = debug
        result.tags = ["attribution": "macos-component-frame", "component": name,
                       "source": path == contents + "MacOS/Zero-K" ? "launcher" : "game"]
        let info = report["bundleInfo"] as? [String: Any]
        result.releaseName = "zkmacos@" + (info?["CFBundleShortVersionString"] as? String ?? "unknown")
        result.dist = info?["CFBundleVersion"] as? String
        result.timestamp = nil
        if let captured = report["captureTime"] as? String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
            if let date = formatter.date(from: captured) { result.timestamp = date }
        }
        return result
    }

    func scan(allowPrompt: Bool = false, completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard isActive else {
            if let completion { DispatchQueue.main.async(execute: completion) }
            return
        }
        queue.async { [self] in
            let since = max(defaults.object(forKey: "MacOSReportsSince") as? Date ?? Date(), Date().addingTimeInterval(-7 * 86400))
            let reports = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
            let files = (try? FileManager.default.contentsOfDirectory(at: reports,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            for file in files where file.pathExtension == "ips" && (file.lastPathComponent.hasPrefix("spring-") || file.lastPathComponent.hasPrefix("Zero-K-")) {
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let date = values.contentModificationDate, date >= since,
                      let size = values.fileSize, size < 8_000_000,
                      let bytes = try? Data(contentsOf: file), let event = Self.crashEvent(bytes, bundle: bundle) else { continue }
                let incident = event.timestamp ?? date
                event.timestamp = incident
                guard incident >= since else { continue }
                let launcherCrash = event.tags?["source"] == "launcher"
                // A native launcher crash belongs to the SDK even if the preference changed later.
                if launcherCrash && coveredByNativeHandler(incident) { continue }
                let key = file.lastPathComponent
                guard !(defaults.stringArray(forKey: "MacOSDeclinedIncidents") ?? []).contains(key) else { continue }
                if automatic("MacAutomaticCrashReporting") {
                    send(event, key: key, selection: launcherCrash ? [] : nil)
                } else if allowPrompt {
                    var asked = defaults.stringArray(forKey: "MacOSAskedIncidents") ?? []
                    let sent = defaults.stringArray(forKey: "MacOSReportedIncidents") ?? []
                    if !asked.contains(key) && !sent.contains(key) {
                        asked.append(key)
                        defaults.set(Array(asked.suffix(1000)), forKey: "MacOSAskedIncidents")
                        prompt(event, key: key)
                        break
                    }
                }
            }
            // Read a bounded tail; only allowlisted constants are transmitted.
            for name in Self.logs {
                let file = data.appendingPathComponent(name)
                guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      date >= max(since, logsSince ?? since), let handle = try? FileHandle(forReadingFrom: file) else { continue }
                defer { try? handle.close() }
                guard let length = try? handle.seekToEnd() else { continue }
                let previous = logOffsets[name] ?? length
                let start = logOffsets[name] == nil || previous > length ? 0 : previous
                try? handle.seek(toOffset: max(start, length > 1_000_000 ? length - 1_000_000 : 0))
                logOffsets[name] = length
                let text = (try? handle.readToEnd()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if let version = Self.gameVersion(text) { defaults.set(version, forKey: "MacOSReportGameVersion") }
                guard automatic("MacAutomaticErrorReporting") else { continue }
                for error in Self.logErrors(text) {
                    let selection = attachmentDefaults()
                    let fields = Self.errorEvent(error, source: "game")
                    if selection.contains("Replay"), let line = text.split(separator: "\n").first(where: { $0.contains(error) }),
                       let range = line.range(of: #"\[f=\s*\d+\]"#, options: .regularExpression),
                       let frame = Double(line[range].filter(\.isNumber)) {
                        fields.context = ["failure": ["frame": frame, "game_seconds": frame / 30]]
                    }
                    send(fields, key: "error:" + error + ":" + Self.buildNumber, selection: selection)
                }
            }
            if let completion {
                prompts.notify(queue: queue) { DispatchQueue.main.async(execute: completion) }
            }
        }
    }

    static func errorEvent(_ message: String, source: String) -> Event {
        let event = Event(level: .error)
        event.message = SentryMessage(formatted: message)
        event.tags = ["attribution": "explicit-macos-error", "source": source]
        return event
    }

    // SDK callbacks can run outside the serial log scanner.
    func reserveReport() -> Bool {
        reportLimit.withLock {
            let day = Int(Date().timeIntervalSince1970 / 86400)
            if defaults.integer(forKey: "MacOSReportDay") != day {
                defaults.set(day, forKey: "MacOSReportDay")
                defaults.set(0, forKey: "MacOSReportCount")
            }
            let count = defaults.integer(forKey: "MacOSReportCount")
            guard count < 10 else { return false }
            defaults.set(count + 1, forKey: "MacOSReportCount")
            return true
        }
    }

    @discardableResult
    func send(_ event: Event, key: String, selection: Set<String>? = nil, prepared: ReportFiles? = nil,
              feedback: String? = nil) -> String? {
        guard isActive else { return nil }
        var sent = defaults.stringArray(forKey: "MacOSReportedIncidents") ?? []
        guard !sent.contains(key), reserveReport() else { return nil }
        let incident = event.timestamp ?? Date()
        let attachments = selection ?? attachmentDefaults()
        let capture = prepared == nil && attachments.contains("Screenshot") && event.level != .fatal
        let screenshotAfter = capture ? Date() : nil
        if capture {
            try? Data().write(to: data.appendingPathComponent("macos-report-screenshot"), options: .atomic)
            Thread.sleep(forTimeInterval: 2)
            try? FileManager.default.removeItem(at: data.appendingPathComponent("macos-report-screenshot"))
        }
        let files = prepared ?? reportFiles(attachments, incident: incident, screenshotAfter: screenshotAfter)
        var contexts = event.context ?? [:]
        if let game = files.match { contexts["match"] = game.filter { $0.key != "replay" } }
        contexts["attachments"] = ["included": files.bytes.keys.sorted().joined(separator: ", "), "notes": files.notes.joined(separator: "; ")]
        if let bytes = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Resources/port-build.json")),
           let build = try? JSONSerialization.jsonObject(with: bytes) as? [String: String] {
            contexts["port_build"] = build
        }
        if let gameVersion = defaults.string(forKey: "MacOSReportGameVersion") {
            contexts["game"] = ["version": gameVersion]
        }
        event.context = contexts
        guard isActive else { return nil }
        if prepared == nil {
            let setting = event.level == .fatal ? "MacAutomaticCrashReporting" : "MacAutomaticErrorReporting"
            guard automatic(setting), attachments.isSubset(of: attachmentDefaults()) else { return nil }
        }
        let related = event.level == .fatal ? nil : launchTrace.withLock { $0 }
        let id = SentrySDK.capture(event: event) { scope in
            if let related { scope.span = related }
            for (name, bytes) in files.bytes {
                scope.addAttachment(Attachment(data: bytes, filename: name))
            }
        }
        guard id != .empty else { return nil }
        if let feedback, isActive {
            SentrySDK.capture(feedback: SentryFeedback(message: feedback, name: nil, email: nil,
                                                     source: .custom, associatedEventId: id))
        }
        // The SDK owns retries. This ID means queued, not accepted by the server.
        sent.append(key)
        defaults.set(Array(sent.suffix(1000)), forKey: "MacOSReportedIncidents")
        return id.sentryIdString
    }
}

nonisolated struct ReportFiles {
    var bytes: [String: Data] = [:]
    var notes: [String] = []
    var match: [String: Any]?
}

extension CrashReporting {
    nonisolated static let attachmentOptions = [("Replay", "Replay and game timestamp"), ("Logs", "Full logs"),
                                    ("Screenshot", "Engine screenshot"), ("Configuration", "Configuration data")]

    nonisolated func attachmentDefaults() -> Set<String> {
        Set(Self.attachmentOptions.map(\.0).filter { Self.configuration(data: data, key: "MacReport" + $0) })
    }

    nonisolated private func boundedFile(_ file: URL) -> Data? {
        let path = file.resolvingSymlinksInPath().path
        guard path.hasPrefix(data.resolvingSymlinksInPath().path + "/"),
              let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 20_000_000 else { return nil }
        return try? Data(contentsOf: file)
    }

    nonisolated func gameContext(incident: Date) -> [String: Any]? {
        guard let bytes = boundedFile(data.appendingPathComponent("macos-report-game.json")),
              let context = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let observed = context["observed_at"] as? Double,
              let started = context["started_at"] as? Double, started <= incident.timeIntervalSince1970,
              abs(observed - incident.timeIntervalSince1970) <= 15 else { return nil }
        var result: [String: Any] = [:]
        for key in ["game", "version", "map", "game_id", "replay"] {
            if let value = context[key] as? String { result[key] = String(value.prefix(512)) }
        }
        for key in ["frame", "observed_at", "started_at"] {
            if let value = context[key] as? Double, value.isFinite, value >= 0 { result[key] = value }
        }
        if let frame = result["frame"] as? Double { result["game_seconds"] = frame / 30 }
        return result
    }

    nonisolated static func sanitizedConfiguration(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, item) in dictionary {
                let lower = key.lowercased()
                if ["password", "passwd", "token", "secret", "account", "user", "login", "email", "chat", "friend", "cookie", "credential", "address", "path", "directory"].contains(where: lower.contains) { continue }
                result[key] = sanitizedConfiguration(item)
            }
            return result
        }
        if let array = value as? [Any] { return array.map(sanitizedConfiguration) }
        if let string = value as? String {
            if string.contains("/Users/") || string.contains("/home/") || string.contains("://") { return "[redacted]" }
        }
        return value
    }

    nonisolated func reportFiles(_ selection: Set<String>, incident: Date, context: [String: Any]? = nil,
                                 screenshotAfter: Date? = nil, configurationAfter: Date? = nil) -> ReportFiles {
        var files = ReportFiles()
        let context = selection.contains("Replay") ? (context ?? gameContext(incident: incident)) : nil
        files.match = context
        if selection.contains("Replay") {
            if let replay = context?["replay"] as? String {
                let file = replay.hasPrefix("/") ? URL(fileURLWithPath: replay) : data.appendingPathComponent(replay)
                let directory = data.appendingPathComponent("demos").resolvingSymlinksInPath().path + "/"
                if ["sdf", "sdfz"].contains(file.pathExtension.lowercased()), file.resolvingSymlinksInPath().path.hasPrefix(directory), let bytes = boundedFile(file), !bytes.isEmpty {
                    files.bytes["replay." + file.pathExtension] = bytes
                } else { files.notes.append("Replay unavailable or over 20 MB; hard crashes may not save a replay") }
            } else { files.notes.append("No replay confidently associated with this incident") }
        }
        if selection.contains("Logs") {
            for name in Self.logs {
                let matched = previousLogDates[name].map { abs($0.timeIntervalSince(incident)) <= 60 } ?? false
                let bytes = incident < launchedAt ? (matched ? previousLogs[name] : nil) : boundedFile(data.appendingPathComponent(name))
                if let bytes { files.bytes[name.replacingOccurrences(of: "/", with: "-")] = bytes }
                else { files.notes.append(name + " unavailable, not matched to this incident, or over 20 MB") }
            }
        }
        if selection.contains("Screenshot") {
            let screenshots = data.appendingPathComponent("screenshots")
            let candidates = (try? FileManager.default.contentsOfDirectory(at: screenshots, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let start = screenshotAfter?.timeIntervalSince1970 ?? context?["started_at"] as? Double ?? incident.timeIntervalSince1970 - 5
            let end = screenshotAfter == nil ? incident.addingTimeInterval(5) : Date().addingTimeInterval(5)
            let image = candidates.filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }.compactMap { file -> (URL, Date)? in
                guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      date.timeIntervalSince1970 >= start, date <= end else { return nil }
                return (file, date)
            }.sorted { $0.1 > $1.1 }.first
            if let image, let bytes = boundedFile(image.0) {
                files.bytes["engine-screenshot." + image.0.pathExtension] = bytes
                files.notes.append("Screenshot captured at " + ISO8601DateFormatter().string(from: image.1))
            }
            else { files.notes.append("No matching engine screenshot; fresh capture is unavailable after a crash") }
        }
        if selection.contains("Configuration") {
            if let bytes = boundedFile(data.appendingPathComponent("springsettings.cfg")), let text = String(data: bytes, encoding: .utf8) {
                var values: [String: String] = [:]
                for line in text.split(separator: "\n") {
                    let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if pair.count == 2 { values[pair[0]] = pair[1] }
                }
                files.bytes["springsettings-sanitized.json"] = try? JSONSerialization.data(withJSONObject: Self.sanitizedConfiguration(values), options: [.prettyPrinted, .sortedKeys])
            }
            let lobby = data.appendingPathComponent("macos-report-lobby.json")
            let modified = try? lobby.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let isRecent = configurationAfter.map { start in modified.map { $0 >= start } ?? false } ?? true
            if isRecent,
               let bytes = boundedFile(lobby), let json = try? JSONSerialization.jsonObject(with: bytes) {
                files.bytes["lobby-settings-sanitized.json"] = try? JSONSerialization.data(withJSONObject: Self.sanitizedConfiguration(json), options: [.prettyPrinted, .sortedKeys])
            } else { files.notes.append("Lobby preference export unavailable") }
        }
        var size = 0
        for name in files.bytes.keys.sorted() {
            let count = files.bytes[name]!.count
            if size + count > 35_000_000 {
                files.bytes.removeValue(forKey: name)
                files.notes.append(name + " omitted: 35 MB total limit")
            } else {
                size += count
            }
        }
        return files
    }

    @MainActor func pollManualRequest() {
        guard !manualReportOpen else { return }
        let request = data.appendingPathComponent("macos-report-request")
        guard FileManager.default.fileExists(atPath: request.path) else { return }
        guard (try? FileManager.default.removeItem(at: request)) != nil else { return }
        reportBug()
    }

    @MainActor func reportBug() {
        guard !manualReportOpen else { return }
        guard isActive else {
            let alert = NSAlert()
            alert.messageText = "Bug reporting unavailable"
            if !Self.releaseBuild {
                alert.informativeText = "Development builds do not send reports to Sentry."
            } else if lowDataMode == true {
                alert.informativeText = "Telemetry is paused until Low Data Mode turns off."
            } else {
                alert.informativeText = "Bug reports require a verified public release with telemetry enabled."
            }
            alert.runModal()
            return
        }
        manualReportOpen = true
        let event = Event(level: .info)
        event.message = SentryMessage(formatted: "User-submitted ZkMacOS bug report")
        event.tags = ["source": "launcher"]
        compose(event: event, key: UUID().uuidString, crash: false) { self.manualReportOpen = false }
    }

    @MainActor private func compose(event: Event, key: String, crash: Bool,
                                    completion: @escaping @MainActor @Sendable () -> Void = {}) {
        let alert = NSAlert()
        guard isActive else { completion(); return }
        let incident = event.timestamp ?? Date()
        let match = gameContext(incident: incident)
        let launcherCrash = crash && event.tags?["source"] == "launcher"
        alert.messageText = crash ? "Send a macOS-port crash report?" : "Report a Bug"
        alert.informativeText = "Sentry receives a technical report and your selected files. These choices apply once. Files may include names, chat or other private information. Review them before sending."
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: crash ? 116 : 208))
        let description = NSTextField(wrappingLabelWithString: "")
        if !crash {
            description.isEditable = true
            description.isSelectable = true
            description.isBezeled = true
            description.drawsBackground = true
            description.placeholderString = "What happened? How can we reproduce it?"
            description.frame = NSRect(x: 0, y: 124, width: 420, height: 80)
            view.addSubview(description)
            alert.window.initialFirstResponder = description
        }
        let initial = attachmentDefaults()
        var boxes: [(String, NSButton)] = []
        if !launcherCrash {
            for (index, option) in Self.attachmentOptions.enumerated() {
                let box = NSButton(checkboxWithTitle: option.1, target: nil, action: nil)
                box.frame = NSRect(x: 0, y: 90 - index * 28, width: 420, height: 24)
                box.state = initial.contains(option.0) ? .on : .off
                view.addSubview(box); boxes.append((option.0, box))
            }
            alert.accessoryView = view
        }
        alert.addButton(withTitle: "Review Report")
        alert.addButton(withTitle: crash ? "Don’t Send" : "Cancel")
        NSApplication.shared.activate()
        var answer = alert.runModal()
        var message = description.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        while !crash && answer == .alertFirstButtonReturn && (message.isEmpty || message.count > 4096) {
            alert.messageText = "Describe the bug in 1–4096 characters"
            answer = alert.runModal()
            message = description.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let feedback = crash ? nil : message
        guard uploadsAllowed, answer == .alertFirstButtonReturn else {
            if crash {
                queue.async { [self] in
                    var declined = defaults.stringArray(forKey: "MacOSDeclinedIncidents") ?? []
                    declined.append(key); defaults.set(Array(declined.suffix(1000)), forKey: "MacOSDeclinedIncidents")
                    DispatchQueue.main.async(execute: completion)
                }
            } else { completion() }
            return
        }
        let selection = Set(boxes.filter { $0.1.state == .on }.map(\.0))
        let screenshotAfter = !crash && selection.contains("Screenshot") ? Date() : nil
        let configurationAfter = !crash && selection.contains("Configuration") ? Date() : nil
        if screenshotAfter != nil {
            try? Data().write(to: data.appendingPathComponent("macos-report-screenshot"), options: .atomic)
        }
        if configurationAfter != nil {
            try? Data().write(to: data.appendingPathComponent("macos-report-configuration"), options: .atomic)
        }
        queue.asyncAfter(deadline: .now() + (screenshotAfter != nil || configurationAfter != nil ? 2 : 0)) { [self] in
            if screenshotAfter != nil { try? FileManager.default.removeItem(at: data.appendingPathComponent("macos-report-screenshot")) }
            if configurationAfter != nil { try? FileManager.default.removeItem(at: data.appendingPathComponent("macos-report-configuration")) }
            let files = reportFiles(selection, incident: incident, context: match, screenshotAfter: screenshotAfter,
                                    configurationAfter: configurationAfter)
            DispatchQueue.main.async { [self] in
                guard uploadsAllowed else { completion(); return }
                let review = NSAlert()
                review.messageText = "Review report attachments"
                let listing = files.bytes.keys.sorted().map { "\($0): \(files.bytes[$0]!.count) bytes" }.joined(separator: "\n")
                let details = feedback ?? event.exceptions?.first?.value ?? "Crash"
                review.informativeText = "\(details)\n\n\(Self.hardwareSummary)\n\n\(listing.isEmpty ? "No attachments." : listing)\n\(files.notes.joined(separator: "\n"))\n\nQueue the technical report and listed files with Sentry?"
                review.addButton(withTitle: "Upload")
                review.addButton(withTitle: "Cancel")
                // A local review folder is kept until the dialog closes.
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                for (name, bytes) in files.bytes { try? bytes.write(to: folder.appendingPathComponent(name)) }
                // NSAlert supports an additional action without dismissing the report.
                review.addButton(withTitle: "Inspect Files…")
                var choice = review.runModal()
                while choice == .alertThirdButtonReturn {
                    NSWorkspace.shared.open(folder)
                    choice = review.runModal()
                }
                try? FileManager.default.removeItem(at: folder)
                guard choice == .alertFirstButtonReturn else {
                    if crash {
                        queue.async { [self] in
                            var declined = defaults.stringArray(forKey: "MacOSDeclinedIncidents") ?? []
                            declined.append(key)
                            defaults.set(Array(declined.suffix(1000)), forKey: "MacOSDeclinedIncidents")
                            DispatchQueue.main.async(execute: completion)
                        }
                    } else { completion() }
                    return
                }
                queue.async { [self] in
                    let id = send(event, key: key, selection: selection, prepared: files, feedback: feedback)
                    DispatchQueue.main.async {
                        let result = NSAlert()
                        result.messageText = id == nil ? "Report could not be queued" : "Report queued"
                        result.informativeText = id.map { "Sentry reference \($0). Delivery has not been confirmed." }
                            ?? "Check your telemetry settings or try again later. There is a limit of ten reports per day."
                        result.runModal()
                        completion()
                    }
                }
            }
        }
    }
}
