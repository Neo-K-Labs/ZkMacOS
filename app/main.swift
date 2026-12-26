import AppKit
import Foundation
import Darwin
#if !CRASH_REPORT_TESTS && !UPDATE_CHECK_TESTS
// Only direct --engine runs use this delegate. Normal launches use SwiftUI.
final class DirectEngineDelegate: NSObject, NSApplicationDelegate {
    var process: Process?
    var childStatus: Int32 = 0
    var exitTimer: Timer?
    var reporting: CrashReporting?
    var reportTimer: Timer?
    var reportTicks = 0
    var finishingReports = false
    var crashReportReadyAfter: Date?

    func gameIsRunning() -> Bool {
        process?.isRunning == true || GameFiles.isRunning(in: Bundle.main.bundleURL)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await reporting?.monitorNetwork { [weak self] in
                self?.reporting?.scan(allowPrompt: true)
            }
        }
        reportTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                reporting?.pollManualRequest()
                reportTicks += 1
                if reportTicks % 30 == 0 { reporting?.scan() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        reporting?.networkTask?.cancel()
        reporting?.closeSDK()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        gameIsRunning() ? .terminateCancel : .terminateNow
    }

    func childDidExit(_ status: Int32) {
        childStatus = status
        if status != 0 { crashReportReadyAfter = Date().addingTimeInterval(3) }
        finishWhenGameExits()
        if gameIsRunning() || crashReportReadyAfter != nil {
            exitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.finishWhenGameExits()
            }
        }
    }

    func finishWhenGameExits() {
        guard !gameIsRunning() else { return }
        if let ready = crashReportReadyAfter, Date() < ready { return }
        guard !finishingReports else { return }
        finishingReports = true
        exitTimer?.invalidate()
        exitTimer = nil
        reportTimer?.invalidate()
        if let reporting {
            reporting.scan(allowPrompt: true) { [self] in finishTermination() }
        } else {
            finishTermination()
        }
    }

    func finishTermination() {
        guard !gameIsRunning() else {
            finishingReports = false
            exitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.finishWhenGameExits()
            }
            return
        }
        NSApplication.shared.terminate(nil)
    }
}
#endif

#if CRASH_REPORT_TESTS
CrashReportChecks.run()
#elseif UPDATE_CHECK_TESTS
UpdateChecks.run()
#else
// Keep the direct engine entry point for tooling without starting SwiftUI or Sparkle.
let arguments = Array(CommandLine.arguments.dropFirst())
let engineOnly = arguments.first == "--engine"
if !engineOnly {
    MyApp.main()
    exit(0)
}

umask(0o077)
let game = GameFiles(bundle: .main)
let delegate = DirectEngineDelegate()

do {
    try game.prepare()
    delegate.reporting = CrashReporting(data: game.data)
    let (process, output) = try game.makeProcess(engineOnly: true)
    delegate.process = process
    process.terminationHandler = { finished in
        DispatchQueue.main.async { delegate.childDidExit(finished.terminationStatus) }
    }
    process.arguments = game.engineArguments + Array(arguments.dropFirst())
    try game.start(process, output: output, engineOnly: true)
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
    exit(delegate.childStatus)
} catch {
    let alert = NSAlert()
    alert.messageText = "Zero-K could not start"
    alert.informativeText = error.localizedDescription
    alert.runModal()
    exit(1)
}
#endif
