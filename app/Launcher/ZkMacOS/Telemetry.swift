import AppKit
import Darwin
import Foundation
import IOKit
import Network
import os
@_spi(Private) @preconcurrency import Sentry

extension CrashReporting {
    nonisolated var isActive: Bool { active.withLock { $0 } && uploadsAllowed }

    nonisolated private static func hardwareString(_ key: String) -> String {
        var length = 0
        guard sysctlbyname(key, nil, &length, nil, 0) == 0, length > 0 else { return "Unknown" }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname(key, &bytes, &length, nil, 0) == 0 else { return "Unknown" }
        return String(cString: bytes)
    }

    nonisolated static let model: String = {
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard product != 0 else { return hardwareString("hw.model") }
        defer { IOObjectRelease(product) }
        guard let bytes = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, nil, 0)?
            .takeRetainedValue() as? Data,
              let label = String(data: bytes.prefix { $0 != 0 }, encoding: .utf8), !label.isEmpty else {
            return hardwareString("hw.model")
        }
        return label
    }()
    nonisolated static let chip = hardwareString("machdep.cpu.brand_string")
    nonisolated static let memory = ProcessInfo.processInfo.physicalMemory
    nonisolated static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()
    nonisolated static var hardwareSummary: String {
        "\(model) · \(chip) · \(memory >> 30) GB · macOS \(osVersion)"
    }

    // Only this app's private SDK directory. Cached envelopes bypass beforeSend on retry.
    nonisolated func discardCache() {
        guard Self.releaseBuild else { return }
        defaults.removeObject(forKey: "MacOSSentryPolicy")
        try? FileManager.default.removeItem(at: cache)
    }

    // Wait for an actual path before starting the SDK. URLSession enforces the
    // same policy during handoffs, before the monitor can deliver a change.
    @MainActor func monitorNetwork(_ changed: @escaping @MainActor () -> Void) async {
        guard uploadsAllowed, networkTask == nil else { return }
        var paths = NWPathMonitor().makeAsyncIterator()
        guard let first = await paths.next(), uploadsAllowed, !Task.isCancelled else { return }
        networkTask = Task { [weak self] in
            while let path = await paths.next(), !Task.isCancelled {
                guard let self else { return }
                await networkChanged(constrained: path.isConstrained)
                changed()
            }
        }
        await networkChanged(constrained: first.isConstrained)
        changed()
    }

    @MainActor func networkChanged(constrained: Bool, sampleRate: Double = 1) async {
        // An offline path may report unconstrained before GitHub is reachable.
        // Retry verification on the next path update if startup did not complete.
        guard lowDataMode != constrained || (!constrained && !isActive) else { return }
        lowDataMode = constrained
        networkGeneration += 1
        if constrained {
            defaults.set(true, forKey: "MacOSReportingPaused")
            pause()
            return
        }
        guard uploadsAllowed else { return }
        await startSDK(sampleRate: sampleRate)
    }

    // SDK shutdown creates a final session task. Invalidating the session before
    // that task is created throws an Objective-C exception in Foundation.
    nonisolated final class UploadGate: NSObject, URLSessionTaskDelegate {
        let closed = OSAllocatedUnfairLock(initialState: false)
        let data: URL

        init(data: URL) { self.data = data }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            if closed.withLock({ $0 }) || CrashReporting.configuration(data: data, key: "MacDisableAllTelemetry") {
                task.cancel()
            }
        }
    }

    @MainActor func pause() {
        uploads?.closed.withLock { $0 = true }
        session?.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        closeSDK()
        launch = nil
        launchTrace.withLock { $0 = nil }
        for name in ["macos-launch-request", "macos-lobby-ready", "macos-replay-time", "macos-replay-time.tmp"] {
            try? FileManager.default.removeItem(at: data.appendingPathComponent(name))
        }
    }

    @MainActor private func sdkOptions(cache: URL) -> Options {
        let options = Options()
        options.dsn = Self.dsn
        options.releaseName = "zkmacos@" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development")
        options.environment = "production"
        options.dist = Self.buildNumber
        options.cacheDirectoryPath = cache.path
        options.attachStacktrace = false
        options.beforeSend = { [weak self] event in self?.filter(event) }
        return options
    }

    @MainActor private func startSDK(sampleRate: Double) async {
        let generation = networkGeneration
        guard uploadsAllowed, !active.withLock({ $0 }) else { return }
        #if !CRASH_REPORT_TESTS
        let published = await UpdateChannel.publishedRelease()
        guard generation == networkGeneration, uploadsAllowed, !Task.isCancelled else { return }
        guard published else {
            defaults.set(false, forKey: "MacOSLastBuildWasRelease")
            return
        }
        guard reviewMigrationIfNeeded() else { return }
        #endif
        guard !Task.isCancelled, generation == networkGeneration, lowDataMode == false, uploadsAllowed, !active.withLock({ $0 }) else { return }
        if defaults.bool(forKey: "MacOSReportingPaused") {
            resumeScanning()
            defaults.removeObject(forKey: "MacOSReportingPaused")
        }
        let crashes = automatic("MacAutomaticCrashReporting")
        let errors = automatic("MacAutomaticErrorReporting")
        let attachments = attachmentDefaults()
        let policy = [crashes, errors] + Self.attachmentOptions.map { attachments.contains($0.0) }
        let files = FileManager.default
        do {
            try files.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if defaults.array(forKey: "MacOSSentryPolicy") as? [Bool] != policy {
                for file in try files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
                    where file.lastPathComponent != "INSTALLATION" {
                    try files.removeItem(at: file)
                }
                defaults.set(policy, forKey: "MacOSSentryPolicy")
            }
        } catch { return }

        // Remember which process lifetimes had native capture. A delayed .ips file
        // can arrive after a restart or after the player switches to manual review.
        nativeHandlerInstalled = crashes
        recordCrashMode(native: crashes)
        let options = sdkOptions(cache: cache)
        uploads = UploadGate(data: data)
        session = URLSession(configuration: configuration, delegate: uploads, delegateQueue: nil)
        options.urlSession = session
        options.shutdownTimeInterval = 2
        options.enableAutoSessionTracking = true
        options.enableCrashHandler = crashes
        options.enableMemoryIntrospection = false
        options.enableUncaughtNSExceptionReporting = false
        options.enableMetricKit = errors
        options.enableMetricKitRawPayload = false
        options.enableAppHangTracking = false
        options.sendDefaultPii = false
        options.maxAttachmentSize = 20_000_000
        options.enableSwizzling = false
        options.enableDataSwizzling = false
        options.enableFileManagerSwizzling = false
        options.enableScopePersistence = false
        options.enableAutoBreadcrumbTracking = false
        options.enableNetworkBreadcrumbs = false
        options.enableCaptureFailedRequests = false
        options.enableAutoPerformanceTracing = false
        options.enableNetworkTracking = false
        options.enableFileIOTracing = false
        options.tracePropagationTargets = []
        options.tracesSampleRate = NSNumber(value: sampleRate)
        options.beforeSendLog = { _ in nil }
        options.beforeSendMetric = { [weak self] metric in
            guard self?.isActive == true else { return nil }
            var clean = metric
            clean.attributes = metric.attributes.filter {
                ["sentry.sdk.name", "sentry.sdk.version", "sentry.release", "sentry.environment",
                 "mode", "outcome", "chip", "ram_gb", "macos"].contains($0.key)
            }
            return clean
        }
        guard uploadsAllowed else { return }
        defaults.set(true, forKey: "MacOSLastBuildWasRelease")
        active.withLock { $0 = true }
        SentrySDK.start(options: options)
        // Cocoa 9.38 skips beforeSend for feedback, including its default device
        // fields. This pinned SDK hook runs after enrichment on feedback too.
        SentryDependencyContainer.sharedInstance().globalEventProcessor.add { [weak self] event in
            event.type == "feedback" ? self?.filter(event) : event
        }
    }

    // Temporary migration UI. Remove with the third stable release after rollout.
    @MainActor private func reviewMigrationIfNeeded() -> Bool {
        let key = "MacOSSentryNoticeSeen"
        if defaults.bool(forKey: key) { return true }
        if FileManager.default.fileExists(atPath: data.appendingPathComponent("springsettings.cfg").path) {
            let notice = NSAlert()
            notice.messageText = "ZkMacOS telemetry is changing"
            notice.informativeText = "Sentry now counts launcher visits with a random installation ID, measures performance and launch outcomes, and reports confirmed compatibility blocks. Crash and error reports default to on. Saved choices are kept. You can disable all telemetry before anything is sent."
            notice.addButton(withTitle: "Continue")
            notice.addButton(withTitle: "Review Settings")
            if notice.runModal() != .alertFirstButtonReturn {
                let review = NSAlert()
                review.messageText = "Telemetry settings"
                review.informativeText = "Completely disabling telemetry overrides both report settings. Optional files stay under Settings → Telemetry."
                let options: [(GameFiles.GameSetting, String)] = [
                    (.disableTelemetry, "Completely disable telemetry"),
                    (.automaticCrashReports, "Automatically report crashes"),
                    (.automaticErrorReports, "Automatically report errors and Apple diagnostics")
                ]
                let boxes = options.map { setting, label in
                    let box = NSButton(checkboxWithTitle: label, target: nil, action: nil)
                    box.state = Self.configuration(data: data, key: setting.rawValue) ? .on : .off
                    return box
                }
                let stack = NSStackView(views: boxes)
                stack.orientation = .vertical
                stack.alignment = .leading
                stack.frame.size = stack.fittingSize
                review.accessoryView = stack
                review.addButton(withTitle: "Save and Continue")
                guard review.runModal() == .alertFirstButtonReturn else { return false }
                do {
                    let profile = GameFiles(bundle: .main)
                    for (option, box) in zip(options, boxes) {
                        try profile.setGameSetting(option.0, value: box.state == .on ? 1 : 0)
                    }
                } catch {
                    NSAlert(error: error).runModal()
                    return false
                }
            }
        }
        defaults.set(true, forKey: key)
        if !uploadsAllowed { discardCache() }
        return uploadsAllowed
    }

    @MainActor func closeSDK() {
        let started = active.withLock { value in
            defer { value = false }
            return value
        }
        if started { SentrySDK.close() }
        nativeHandlerInstalled = false
        session?.invalidateAndCancel()
        session = nil
        uploads = nil
    }

    @MainActor func updateCrashMode() {
        guard isActive else { return }
        recordCrashMode(native: nativeHandlerInstalled && automatic("MacAutomaticCrashReporting"))
    }

    nonisolated func recordCrashMode(native: Bool) {
        var history = defaults.array(forKey: "MacOSNativeCrashPeriods") as? [Double] ?? []
        guard ((history.last ?? 0) > 0) != native else { return }
        // SentryCrash stores the occurrence time at whole-second precision.
        let now = Date().timeIntervalSince1970
        history.append(native ? floor(now) : -now)
        defaults.set(Array(history.suffix(100)), forKey: "MacOSNativeCrashPeriods")
    }

    nonisolated func coveredByNativeHandler(_ incident: Date) -> Bool {
        let history = defaults.array(forKey: "MacOSNativeCrashPeriods") as? [Double] ?? []
        return (history.last { abs($0) <= incident.timeIntervalSince1970 } ?? 0) > 0
    }

    nonisolated func filter(_ event: Event) -> Event? {
        guard isActive else { return nil }
        // Keep only the SDK's pseudonymous installation ID for affected-user counts.
        if let id = event.user?.userId, UUID(uuidString: id) != nil {
            event.user = User(userId: id)
        } else {
            event.user = nil
        }
        event.serverName = nil
        event.request = nil
        event.breadcrumbs = nil
        event.extra = nil
        if event.tags?["source"] == "compatibility" {
            event.user = nil
            event.context = nil
            event.threads = nil
            event.debugMeta = nil
            return event
        }
        let imported = event.exceptions?.first?.mechanism?.type == "macos_crash_report"
        if imported {
            event.threads = nil
        } else if event.type == nil && event.tags?["source"] == nil {
            let diagnostic = ["mx_hang_diagnostic", "mx_cpu_exception", "mx_disk_write_exception"]
                .contains(event.exceptions?.first?.mechanism?.type ?? "")
            guard diagnostic || (event.level == .fatal && coveredByNativeHandler(event.timestamp ?? Date())),
                  automatic(diagnostic ? "MacAutomaticErrorReporting" : "MacAutomaticCrashReporting"),
                  reserveReport() else { return nil }
            event.tags = ["source": "launcher", "attribution": diagnostic ? "metrickit" : "native"]
            if !diagnostic {
                event.message = nil
                for exception in event.exceptions ?? [] {
                    exception.value = "Launcher crash"
                    exception.mechanism?.data = nil
                    exception.mechanism?.desc = nil
                }
            }
        }
        // Replace SDK-generated device, runtime and culture fields with an allowlist.
        var contexts = (event.context ?? [:]).filter {
            ["trace", "feedback", "failure", "match", "attachments", "port_build", "game"].contains($0.key)
        }
        if imported { contexts.removeValue(forKey: "trace") }
        contexts["device"] = ["model": Self.model, "processor_description": Self.chip, "memory_size": Self.memory]
        contexts["os"] = ["name": "macOS", "version": Self.osVersion]
        event.context = contexts
        for image in event.debugMeta ?? [] {
            image.codeFile = image.codeFile.map { ($0 as NSString).lastPathComponent }
        }
        for thread in event.threads ?? [] { thread.name = nil }
        let stacks = (event.threads ?? []).compactMap(\.stacktrace) + (event.exceptions ?? []).compactMap(\.stacktrace)
        for stack in stacks {
            for frame in stack.frames {
                frame.package = frame.package.map { ($0 as NSString).lastPathComponent }
                frame.fileName = frame.fileName.map { ($0 as NSString).lastPathComponent }
                frame.vars = nil
            }
        }
        return event
    }
}

extension CrashReporting {
    nonisolated func trace(_ name: String) -> (any Sentry.Span)? {
        guard isActive else { return nil }
        return SentrySDK.startTransaction(name: name, operation: name, bindToScope: false)
    }

    nonisolated func duration(_ name: String, since start: Date, outcome: String) {
        guard isActive else { return }
        SentrySDK.metrics.distribution(name, value: max(0, -start.timeIntervalSinceNow),
                                       options: .init(unit: .second, attributes: ["outcome": outcome]))
    }

    @MainActor func beginLaunch(offline: Bool) {
        guard isActive else { return }
        let mode = offline ? "offline" : "online"
        let span = trace("game.launch")
        span?.setTag(value: mode, key: "mode")
        launch = Launch(mode: mode, span: span)
        launchTrace.withLock { $0 = span?.sampled == .yes ? span : nil }
        SentrySDK.metrics.count("game.launch.attempt", value: 1, options: .init(attributes: [
            "mode": mode, "chip": Self.chip, "ram_gb": Int(Self.memory >> 30),
            "macos": String(Self.osVersion.prefix(while: { $0 != "." }))
        ]))
    }

    @MainActor struct Launch {
        let mode: String
        let span: (any Sentry.Span)?
        let start = Date()
        let token = UUID().uuidString
        var waiting: (any Sentry.Span)?
        var finished = false
    }

    @MainActor func waitForLobby() {
        guard let launch, isActive else { return }
        self.launch?.waiting = launch.span?.startChild(operation: "chobby.load")
        let request = data.appendingPathComponent("macos-launch-request")
        try? Data(launch.token.utf8).write(to: request, options: .atomic)
    }

    @MainActor func finishLaunch(_ outcome: String) {
        guard let launch, !launch.finished else { return }
        self.launch?.finished = true
        try? FileManager.default.removeItem(at: data.appendingPathComponent("macos-launch-request"))
        guard isActive else { return }
        let status: SentrySpanStatus = switch outcome {
        case "ready": .ok
        case "cancelled": .cancelled
        case "unknown": .deadlineExceeded
        case "blocked": .failedPrecondition
        default: .internalError
        }
        launch.waiting?.finish(status: status)
        launch.span?.setTag(value: outcome, key: "outcome")
        launch.span?.finish(status: status)
        SentrySDK.metrics.count("game.launch.outcome", value: 1,
                                options: .init(attributes: ["mode": launch.mode, "outcome": outcome]))
        if outcome == "ready" { duration("game.launch.ready", since: launch.start, outcome: outcome) }
    }

    @MainActor func pollLobby(running: Bool, failed: Bool = false) {
        guard let launch, isActive else { return }
        func consume(_ name: String) -> String? {
            let file = data.appendingPathComponent(name)
            guard let attributes = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey]),
                  attributes.isSymbolicLink == false, (attributes.fileSize ?? 0) <= 128,
                  let value = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            try? FileManager.default.removeItem(at: file)
            return value
        }
        if !launch.finished {
            if consume("macos-lobby-ready") == launch.token { finishLaunch("ready") }
            else if !running { finishLaunch(failed ? "early_exit" : "unknown") }
            else if -launch.start.timeIntervalSinceNow > 180 { finishLaunch("unknown") }
        }
        if let reading = consume("macos-replay-time")?.split(separator: " "), reading.count == 2,
           reading[0] == launch.token, let seconds = Double(reading[1]), (0...60).contains(seconds),
           let span = trace("replays.list") {
            span.startTimestamp = Date().addingTimeInterval(-seconds)
            span.finish(status: .ok)
        }
        if !running { self.launch = nil }
    }
}

extension CrashReporting {
    @MainActor func reportCompatibility(_ blocks: [String: String]) {
        guard isActive, !blocks.isEmpty else { return }
        Task {
            guard await UpdateChannel.publishedRelease(latest: true), isActive else { return }
            for (component, required) in blocks {
                captureBlock(component: component, required: required)
            }
        }
    }

    @MainActor func captureBlock(component: String, required: String) {
        let fingerprint = ["compatibility", Self.buildNumber, component, required]
        let key = "MacOSLastBlock." + component
        let identity = fingerprint.joined(separator: ":")
        guard isActive, defaults.string(forKey: key) != identity else { return }
        let event = Event(level: .error)
        event.message = SentryMessage(formatted: "Online Play blocked by upstream \(component) update")
        event.fingerprint = fingerprint
        event.tags = ["source": "compatibility", "component": component, "required": required]
        // A queued alert must never be replayed on a later release. Give it a
        // short-lived transport with no launcher session or reusable offline cache.
        let folder = cache.appendingPathComponent("alert-" + UUID().uuidString)
        let options = sdkOptions(cache: folder)
        options.urlSession = session
        options.sendClientReports = false
        guard let client = SentryClient(options: options) else { return }
        if client.capture(event: event) != .empty { defaults.set(identity, forKey: key) }
        queue.async {
            client.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
