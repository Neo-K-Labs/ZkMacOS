import AppKit
import Foundation
import Sentry
import os

final class ReportTransport: URLProtocol {
    static let offline = OSAllocatedUnfairLock(initialState: false)
    static let bodies = OSAllocatedUnfairLock(initialState: [String]())
    static var payloads: [String] { bodies.withLock { $0 } }
    static func record(_ body: Data) {
        let bytes = body.starts(with: [31, 139]) ? try! ZeroKCompatibility.gunzip(body) : body
        bodies.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(request.url?.host == "localhost.invalid")
        if let body = request.httpBody { Self.record(body) }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let size = stream.read(&buffer, maxLength: buffer.count)
                if size <= 0 { break }
                body.append(contentsOf: buffer.prefix(size))
            }
            Self.record(body)
        }
        if Self.offline.withLock({ $0 }) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct CrashReportChecks {
    static func run() {
        Task { @MainActor in
            await check()
            exit(0)
        }
        RunLoop.main.run()
    }

    @MainActor static func check() async {
        let bundle = URL(fileURLWithPath: "/Applications/Zero-K.app")
        let engine = bundle.appendingPathComponent("Contents/Helpers/Spring.app/Contents/MacOS/spring").path
        let system = "/usr/lib/system/libsystem_kernel.dylib"
        let mesa = bundle.appendingPathComponent("Contents/Helpers/Spring.app/Contents/Frameworks/libgallium-26.3.dylib").path
        func report(path: String = engine, symbol: String = "MacEGLBridge::SwapBuffers()", image: String = engine, firstImage: Int = 1) -> Data {
            let images: [[String: Any]] = [
                ["path": system, "base": 100, "size": 1000, "uuid": UUID().uuidString],
                ["path": image, "base": 2000, "size": 10000, "uuid": UUID().uuidString]]
            let report: [String: Any] = ["procPath": path, "usedImages": images, "faultingThread": 0,
                "threads": [["frames": [["imageIndex": firstImage, "imageOffset": 16, "symbol": symbol],
                                        ["imageIndex": 1, "imageOffset": 32, "symbol": "MacEGLBridge::Init()"]]]],
                "bundleInfo": ["CFBundleShortVersionString": "202610.29.0"],
                "userID": "private-user", "procName": "private-name", "asi": "private-chat"]
            var bytes = Data("{\"bug_type\":\"309\"}\n".utf8)
            bytes.append(try! JSONSerialization.data(withJSONObject: report))
            return bytes
        }
        let event = CrashReporting.crashEvent(report(), bundle: bundle)!
        precondition(event.tags?["source"] == "game")
        let executable = bundle.appendingPathComponent("Contents/MacOS/Zero-K").path
        let launcherCrash = CrashReporting.crashEvent(report(path: executable, image: executable), bundle: bundle)
        precondition(launcherCrash?.tags?["source"] == "launcher")
        precondition(event.exceptions?.first?.stacktrace?.frames.count == 2)
        precondition(event.debugMeta?.first?.codeFile == "spring")
        precondition(CrashReporting.crashEvent(report(symbol: "SomeSimulation::Update()"), bundle: bundle) == nil,
                     "A Mac frame farther down does not attribute a simulation crash")
        precondition(CrashReporting.crashEvent(report(image: mesa), bundle: bundle) != nil)
        precondition(CrashReporting.crashEvent(report(path: "/tmp/other/spring"), bundle: bundle) == nil)
        precondition(CrashReporting.crashEvent(report(image: "/tmp/libgallium-fake.dylib"), bundle: bundle) == nil)
        precondition(CrashReporting.crashEvent(Data("not JSON".utf8), bundle: bundle) == nil)
        precondition(CrashReporting.logErrors("Lua error; [MacHDR] HDR display unavailable; using SDR").isEmpty)
        precondition(CrashReporting.logErrors("[MacEGLBridge] eglInitialize failed: /Users/private-name") == ["[MacEGLBridge] eglInitialize failed"])
        precondition(CrashReporting.logErrors("Error in Update(): LuaUI/Widgets/gui_macos_trackpad.lua:42: private chat") == ["macOS widget error: gui_macos_trackpad.lua"])
        precondition(CrashReporting.logErrors("Loading LuaUI/Widgets/gui_macos_trackpad.lua").isEmpty)
        precondition(CrashReporting.logErrors("Error in Update(): LuaUI/Widgets/gui_upstream.lua:42").isEmpty)
        precondition(CrashReporting.gameVersion("Game: Zero-K v1.13.10.0; user=private") == "Zero-K v1.13.10.0")

        let child = CommandLine.arguments.contains("--crash-child")
        let profile = child ? CommandLine.arguments.last! : UUID().uuidString
        precondition(UUID(uuidString: profile) != nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(profile)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "org.zerok.report-test." + profile
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = directory.appendingPathComponent("springsettings.cfg")
        func write(_ disabled: Int) {
            try! "MacDisableAllTelemetry = \(disabled)\nMacAutomaticCrashReporting = 1\nMacAutomaticErrorReporting = 1\n".write(to: config, atomically: true, encoding: .utf8)
        }
        let transport = URLSessionConfiguration.ephemeral
        transport.protocolClasses = [ReportTransport.self]
        func makeReporter() -> CrashReporting {
            CrashReporting(data: directory, defaults: defaults, configuration: transport)
        }
        func flush() async {
            await Task.detached { SentrySDK.flush(timeout: 3) }.value
            try? await Task.sleep(for: .milliseconds(150))
        }
        func contains(_ text: String) -> Bool {
            ReportTransport.payloads.contains { $0.contains(text) }
        }
        // Optional subprocess test, always isolated from production and outside the normal release checks.
        if child || CommandLine.arguments.contains("--test-native-crash") {
            precondition(CrashReporting.releaseBuild)
            write(0)
            if !child {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                process.arguments = ["--crash-child", profile]
                try! process.run()
                process.waitUntilExit()
                precondition(process.terminationReason == .uncaughtSignal)
                defaults.synchronize()
            }
            let native = makeReporter()
            await native.networkChanged(constrained: false)
            if child {
                defaults.synchronize()
                try? await Task.sleep(for: .milliseconds(300))
                SentrySDK.crash()
                exit(2)
            }
            try? await Task.sleep(for: .seconds(2))
            await flush()
            let crashes = ReportTransport.payloads.filter { $0.contains("Launcher crash") }
            precondition(crashes.count == 1 && crashes[0].contains("instruction_addr"))
            for field in ["\"arch\"", "/Users/", "arm64", "processor_count", "device_app_hash"] {
                precondition(!crashes[0].contains(field), field)
            }
            native.closeSDK()
            print("One native crash was collected on restart with filtered hardware and frames")
            return
        }
        for contents in [Data([0xff]), Data("MacDisableAllTelemetry = 1\n".utf8)] {
            try! contents.write(to: config)
            let disabled = makeReporter()
            await disabled.networkChanged(constrained: false)
            precondition(disabled.disabled && !disabled.isActive && !SentrySDK.isEnabled)
            precondition(ReportTransport.payloads.isEmpty && !FileManager.default.fileExists(atPath: disabled.cache.path))
        }
        try! Data().write(to: config)
        let reporter = makeReporter()
        precondition(!reporter.configuration.allowsConstrainedNetworkAccess)
        await reporter.networkChanged(constrained: true)
        precondition(!SentrySDK.isEnabled && reporter.session == nil)
        await reporter.networkChanged(constrained: false)
        if !CrashReporting.releaseBuild {
            precondition(reporter.disabled && !SentrySDK.isEnabled && ReportTransport.payloads.isEmpty)
            print("Development builds cannot start Sentry")
            return
        }
        precondition(reporter.isActive && reporter.automatic("MacAutomaticCrashReporting") && reporter.automatic("MacAutomaticErrorReporting"))
        await reporter.networkChanged(constrained: false)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(300))
        await flush()
        precondition(contains("\"did\""), "Automatic session missing")
        let identifier = try! Data(contentsOf: reporter.cache.appendingPathComponent("INSTALLATION"))
        reporter.queue.sync {
            let event = CrashReporting.errorEvent("transport verification", source: "game")
            precondition(reporter.send(event, key: "once") != nil)
            precondition(reporter.send(event, key: "once") == nil)
            let feedback = Event(level: .info)
            feedback.tags = ["source": "launcher"]
            feedback.message = SentryMessage(formatted: "attachment test")
            let id = reporter.send(feedback, key: "attachment",
                                   prepared: ReportFiles(bytes: ["fixture.txt": Data("attachment payload".utf8)]),
                                   feedback: "Fixture description")
            precondition(id != nil)
        }
        reporter.beginLaunch(offline: true)
        reporter.waitForLobby()
        let ready = directory.appendingPathComponent("macos-lobby-ready")
        try! Data("stale".utf8).write(to: ready)
        reporter.pollLobby(running: true)
        precondition(reporter.launch?.finished == false)
        try! FileManager.default.moveItem(at: directory.appendingPathComponent("macos-launch-request"), to: ready)
        reporter.pollLobby(running: true)
        reporter.pollLobby(running: true)
        precondition(reporter.launch?.finished == true)
        reporter.pollLobby(running: false)
        await flush()
        precondition(ReportTransport.payloads.filter { $0.contains("transport verification") }.count == 1)
        precondition(ReportTransport.payloads.filter { $0.contains("attachment payload") }.count == 1)
        precondition(contains("Fixture description") && contains("associated_event_id"))
        precondition(contains("chobby.load") && contains("game.launch.attempt") && contains("game.launch.ready"))
        try! "MacReportLogs = 1\nMacReportConfiguration = 1\nMacAutomaticErrorReporting = 0\n".write(to: config, atomically: true, encoding: .utf8)
        let saved = reporter.attachmentDefaults()
        precondition(saved == Set(["Logs", "Configuration"]))
        let now = Date()
        let demos = directory.appendingPathComponent("demos")
        try! FileManager.default.createDirectory(at: demos, withIntermediateDirectories: true)
        try! Data("test replay".utf8).write(to: demos.appendingPathComponent("test.sdfz"))
        let context: [String: Any] = ["observed_at": now.timeIntervalSince1970, "started_at": now.timeIntervalSince1970 - 30,
            "game": "Test mod", "version": "1.2", "map": "Test map", "game_id": "match-123", "frame": 900, "replay": "demos/test.sdfz"]
        try! JSONSerialization.data(withJSONObject: context).write(to: directory.appendingPathComponent("macos-report-game.json"))
        precondition(reporter.gameContext(incident: now)?["game_seconds"] as? Double == 30)
        precondition(reporter.gameContext(incident: now.addingTimeInterval(60)) == nil)
        let selected = reporter.reportFiles(Set(["Replay"]), incident: now)
        precondition(selected.bytes["replay.sdfz"] == Data("test replay".utf8))
        precondition(reporter.reportFiles([], incident: now).match == nil, "Game details require replay opt-in")
        precondition(reporter.attachmentDefaults() == saved, "Manual selection must not mutate settings")
        reporter.recordLauncherError(.startGame)
        reporter.queue.sync {}
        await flush()
        precondition(!contains(CrashReporting.LauncherError.startGame.rawValue))
        write(0)
        reporter.recordLauncherError(.startGame)
        reporter.queue.sync {}
        await flush()
        let launcherEnvelope = ReportTransport.payloads.first { $0.contains("start Zero-K") }!
        precondition(!launcherEnvelope.contains("match-123") && !launcherEnvelope.contains("Test map"))
        let log = directory.appendingPathComponent("infolog.txt")
        let logFolder = directory.appendingPathComponent("log")
        try! FileManager.default.createDirectory(at: logFolder, withIntermediateDirectories: true)
        let large = logFolder.appendingPathComponent("engine-launch.log")
        let small = logFolder.appendingPathComponent("launcher.log")
        try! Data(count: 20_000_000).write(to: log)
        try! Data(count: 15_000_001).write(to: large)
        try! Data(count: 15_000_000).write(to: small)
        let limited = reporter.reportFiles(["Logs"], incident: Date())
        precondition(limited.bytes.values.reduce(0) { $0 + $1.count } == 35_000_000)
        precondition(limited.bytes["log-engine-launch.log"] == nil)
        try! FileManager.default.removeItem(at: large)
        try! FileManager.default.removeItem(at: small)
        try! "[MacEGLBridge] eglInitialize failed: stale session\n".write(to: log, atomically: true, encoding: .utf8)
        reporter.gameWillLaunch()
        reporter.scan()
        reporter.queue.sync {}
        await flush()
        precondition(!contains("eglInitialize failed"))
        try! "[f=900] [MacEGLBridge] eglInitialize failed: private text\n".write(to: log, atomically: true, encoding: .utf8)
        reporter.scan()
        reporter.queue.sync {}
        await flush()
        let gameEnvelope = ReportTransport.payloads.first { $0.contains("eglInitialize failed") }!
        precondition(!gameEnvelope.contains("private text") && !gameEnvelope.contains("game_seconds") && !gameEnvelope.contains("match-123"))
        let clean = CrashReporting.sanitizedConfiguration(["Password": "private-secret", "token": "private-secret", "MacHDR": "1", "nested": ["username": "private-name"]]) as! [String: Any]
        precondition(clean["Password"] == nil && clean["token"] == nil && clean["MacHDR"] as? String == "1")
        var escaping = context
        escaping["replay"] = "../outside.sdfz"
        try! JSONSerialization.data(withJSONObject: escaping).write(to: directory.appendingPathComponent("macos-report-game.json"))
        precondition(reporter.reportFiles(Set(["Replay"]), incident: now).bytes.isEmpty)
        _ = reporter.queue.sync { reporter.send(event, key: "historical", selection: []) }
        await flush()
        precondition(contains("MacOSPortCrash") && contains("MacEGLBridge::Init"))
        for secret in ["private-user", "private-name", "private-chat", "private text", "/Applications/",
                       "/Users/", "\"arch\"", "arm64", "processor_count", "screen_width", "device.name"] {
            precondition(!contains(secret), "Unexpected SDK field \(secret)")
        }
        let beforePause = ReportTransport.payloads.count
        await reporter.networkChanged(constrained: true)
        precondition(!SentrySDK.isEnabled && reporter.session == nil)
        reporter.beginLaunch(offline: true)
        precondition(reporter.launch == nil)
        try? await Task.sleep(for: .milliseconds(300))
        precondition(ReportTransport.payloads.count == beforePause)
        await reporter.networkChanged(constrained: false)
        precondition(SentrySDK.isEnabled && reporter.isActive)
        // Simulate an unrestricted path where startup did not complete.
        // A second unrestricted update must retry without a Low Data Mode toggle.
        reporter.closeSDK()
        precondition(reporter.lowDataMode == false && !reporter.isActive)
        await reporter.networkChanged(constrained: false)
        precondition(SentrySDK.isEnabled && reporter.isActive)
        let resumedSession = reporter.session
        await reporter.networkChanged(constrained: false)
        precondition(reporter.session === resumedSession)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await flush()
        precondition(ReportTransport.payloads.dropFirst(beforePause).contains { $0.contains("\"did\"") })
        reporter.closeSDK()
        try! "MacAutomaticErrorReporting = 0\nMacAutomaticCrashReporting = 0".write(to: config, atomically: true, encoding: .utf8)
        let minimal = makeReporter()
        await minimal.networkChanged(constrained: false, sampleRate: 0)
        precondition(minimal.isActive && !minimal.automatic("MacAutomaticErrorReporting") && !minimal.automatic("MacAutomaticCrashReporting"))
        let second = try! Data(contentsOf: minimal.cache.appendingPathComponent("INSTALLATION"))
        precondition(identifier == second)
        minimal.beginLaunch(offline: false)
        minimal.finishLaunch("blocked")
        minimal.captureBlock(component: "engine", required: "2026.12.01")
        minimal.captureBlock(component: "engine", required: "2026.12.01")
        await flush()
        minimal.queue.sync {}
        let alerts = ReportTransport.payloads.filter { $0.contains("Online Play blocked") }
        precondition(alerts.count == 1 && !alerts[0].contains("\"device\"") && !alerts[0].contains("attachment payload"))
        precondition(ReportTransport.payloads.contains { $0.contains("game.launch.outcome") && $0.contains("blocked") })
        precondition(!alerts[0].contains("user_id") && !alerts[0].contains("\"did\""))
        ReportTransport.offline.withLock { $0 = true }
        let pending = Event(level: .info)
        pending.tags = ["source": "launcher"]
        pending.message = SentryMessage(formatted: "withdrawn fixture")
        _ = minimal.queue.sync { minimal.send(pending, key: "withdrawn", prepared: ReportFiles()) }
        await flush()
        precondition(contains("withdrawn fixture"))
        defaults.set(10, forKey: "MacOSReportCount")
        precondition(!minimal.reserveReport())
        write(1)
        let count = ReportTransport.payloads.count
        minimal.stop()
        await minimal.networkChanged(constrained: true)
        await minimal.networkChanged(constrained: false)
        try? await Task.sleep(for: .milliseconds(300))
        precondition(!SentrySDK.isEnabled && ReportTransport.payloads.count == count)
        precondition(!FileManager.default.fileExists(atPath: minimal.cache.path))
        let attempts = ReportTransport.payloads.filter { $0.contains("withdrawn fixture") }.count
        ReportTransport.offline.withLock { $0 = false }
        write(0)
        let resumed = makeReporter()
        await resumed.monitorNetwork {}
        precondition(resumed.lowDataMode != nil)
        if resumed.isActive { await flush() }
        precondition(ReportTransport.payloads.filter { $0.contains("withdrawn fixture") }.count == attempts)
        resumed.stop()
        print("Release SDK sessions, feedback, reports, launch metrics, traces, alerts, privacy and opt-out passed")
    }
}
