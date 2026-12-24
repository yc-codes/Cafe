import Cocoa
import UserNotifications

/// Closed-lid mode. Everything except `.off` means Cafe may have changed the system sleep setting.
private enum LidState {
    case off
    case requesting // checking the setting or waiting for the administrator prompt
    case on
    case stopping   // waiting for the helper, then confirming normal sleep is back
    case failed     // normal sleep was not confirmed; needs the user
    case recovering // the user asked to restore normal sleep
}

/// One privileged run. Late callbacks compare identity so they can't affect a newer run.
private final class LidRun {
    var process: Process?
    var ended = false
    var cancelled = false   // stopped while the password prompt was open
    var interrupted = false // something else turned the setting off
    let folder: URL
    var sessionFile: URL { folder.appendingPathComponent("active") }
    var outputFile: URL { folder.appendingPathComponent("output") }

    init(in support: URL) {
        folder = support.appendingPathComponent("lid-" + UUID().uuidString)
    }

    /// Nil unless the name is exactly one Cafe generates.
    init?(leftover name: String, in support: URL) {
        guard name.hasPrefix("lid-"), let id = UUID(uuidString: String(name.dropFirst(4))),
              name == "lid-" + id.uuidString else { return nil }
        folder = support.appendingPathComponent(name)
    }

    /// Removes only the files Cafe made, and the folder only if that leaves it empty.
    func removeLeftover() {
        unlink(sessionFile.path)
        unlink(outputFile.path)
        rmdir(folder.path)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem!
    private let summary = NSMenuItem()
    private let toggleItem = NSMenuItem()
    private var caffeinate: Process?
    private let lidItem = NSMenuItem()
    private let restoreItem = NSMenuItem()
    private var presetItems: [NSMenuItem] = []
    private var lid = LidState.off
    private var lidRun: LidRun?
    private var lidNote: String?
    private var lidLock: Int32? // held until this process exits; see claimLid
    private var sleepDisabled: Bool? // last value read from the system
    private var confirming = false
    private var quitRequested = false
    private var quitPending = false
    private var sessionID = 0
    private var startFailed = false
    private var autoOffTimer: Timer?
    private var active: Bool { caffeinate != nil }

    private lazy var confirmLid: () -> Bool = { [unowned self] in self.showLidWarning() }
    private lazy var confirmQuit: () -> Bool = { [unowned self] in self.showQuitWarning() }
    private let pmsetQueue = DispatchQueue(label: "Cafe.pmset", qos: .userInitiated)
    /// Fixed rather than taken from the bundle ID, so every build of Cafe shares one lock and record.
    private let supportFolder = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("io.github.yc-codes.Cafe/closed-lid")
    /// Exists from just before the helper starts until normal sleep is confirmed, so a crash,
    /// force quit or power loss is noticed the next time Cafe opens.
    private var pendingFile: URL { supportFolder.appendingPathComponent("restore-pending") }

    /// macOS shows its own password prompt. Cafe never sees or stores the password.
    private static let adminScript = [
        "on run argv",
        "set command to \"/bin/bash -p -c \" & quoted form of (item 1 of argv) & \" cafe-lid\"",
        "repeat with i from 2 to count of argv",
        "set command to command & \" \" & quoted form of (item i of argv)",
        "end repeat",
        "do shell script command with prompt \"Cafe needs permission to change the system sleep setting.\" with administrator privileges",
        "end run",
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        summary.isEnabled = false
        menu.addItem(summary)
        toggleItem.target = self
        toggleItem.action = #selector(toggle)
        menu.addItem(toggleItem)
        lidItem.target = self
        lidItem.action = #selector(toggleLid)
        menu.addItem(lidItem)
        restoreItem.title = "Restore Normal Sleep…"
        restoreItem.target = self
        restoreItem.action = #selector(restoreSleep)
        menu.addItem(restoreItem)
        menu.addItem(.separator())
        addDuration(to: menu, "Awake for 30 minutes", 30 * 60)
        addDuration(to: menu, "Awake for 1 hour", 60 * 60)
        addDuration(to: menu, "Awake for 2 hours", 2 * 60 * 60)
        addDuration(to: menu, "Awake for 5 hours", 5 * 60 * 60)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "").target = self
        statusItem.menu = menu
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(checkExpiry), name: NSWorkspace.didWakeNotification, object: nil
        )
        claimLid()
        startTimedSession(seconds: 30 * 60)
    }

    func menuWillOpen(_ menu: NSMenu) {
        claimLid() // the Cafe that managed closed-lid mode may have quit
        refreshSleepDisabled()
    }

    @objc private func checkExpiry() {
        if let timer = autoOffTimer, timer.fireDate <= Date() { stopAssertion() }
        refreshSleepDisabled()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        stopAssertion()
        switch lid {
        case .off:
            return .terminateNow
        case .failed:
            // Only a Quit from the menu asks. Never hold up logout or shutdown with an alert.
            let quit = !quitRequested || confirmQuit()
            quitRequested = false
            return quit ? .terminateNow : .terminateCancel
        case .requesting, .on, .stopping, .recovering:
            if lid == .recovering { lidRun?.process?.terminate() }
            quitPending = true
            updateIcon()
            return .terminateLater
        }
    }

    /// Finishes a quit that was waiting for normal sleep to be confirmed.
    private func resolveQuit() {
        guard quitPending else { return }
        let quit = lid == .off || !quitRequested || confirmQuit()
        quitPending = false
        quitRequested = false
        updateIcon()
        NSApplication.shared.reply(toApplicationShouldTerminate: quit)
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopAssertion()
    }

    private func addDuration(to menu: NSMenu, _ title: String, _ seconds: TimeInterval) {
        let item = NSMenuItem(title: title, action: #selector(activateFor(_:)), keyEquivalent: "")
        item.representedObject = seconds
        item.target = self
        menu.addItem(item)
        presetItems.append(item)
    }

    @objc private func activateFor(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else { return }
        startTimedSession(seconds: seconds)
    }

    private func startTimedSession(seconds: TimeInterval) {
        if !active { startAssertion() }
        guard active else { return }
        autoOffTimer?.invalidate()
        let timer = Timer(fire: Date().addingTimeInterval(seconds), interval: 0, repeats: false) { [weak self] _ in
            self?.stopAssertion()
        }
        autoOffTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        updateIcon()
        notifySessionStarted(seconds: seconds)
    }

    private func notifySessionStarted(seconds: TimeInterval) {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .full
        guard let duration = formatter.string(from: seconds) else { return }

        notify(title: "Cafe started", body: "Keeping your Mac awake for \(duration).")
    }

    private func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, error in
            if let error {
                NSLog("Cafe notification authorization failed: %@", error.localizedDescription)
            }
            guard granted else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(request) { error in
                if let error {
                    NSLog("Cafe notification failed: %@", error.localizedDescription)
                }
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    @objc private func toggle() {
        if active { stopAssertion() } else { startAssertion() }
    }

    @objc private func quit() {
        quitRequested = true
        NSApplication.shared.terminate(nil)
    }

    private func showQuitWarning() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Normal sleep isn’t restored"
        alert.informativeText = "Your Mac may not sleep, even with the lid closed. To fix this, stay open and choose Restore Normal Sleep from the Cafe menu."
        alert.addButton(withTitle: "Stay Open")
        alert.addButton(withTitle: "Quit Anyway")
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: - Awake session (never needs special permission)

    private func startAssertion() {
        guard !quitPending else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-dimsu", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        process.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                guard let self, self.caffeinate === child else { return }
                self.startFailed = true
                self.stopAssertion()
            }
        }
        do {
            try process.run()
            caffeinate = process
            sessionID += 1
            startFailed = false
            lidNote = nil
            refreshSleepDisabled()
        } catch {
            startFailed = true
            NSLog("Cafe could not start caffeinate: %@", error.localizedDescription)
        }
        updateIcon()
    }

    private func stopAssertion() {
        autoOffTimer?.invalidate()
        autoOffTimer = nil
        let child = caffeinate
        caffeinate = nil
        if let child, child.isRunning { child.terminate() }
        lidNote = nil
        stopLid()
        updateIcon()
    }

    // MARK: - Closed-lid mode (opt-in, one session at a time)

    @objc private func toggleLid() {
        switch lid {
        case .off: enableLid()
        case .requesting, .on: stopLid()
        case .stopping, .failed, .recovering: break
        }
    }

    private func showLidWarning() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Keep this Mac awake with the lid closed?"
        alert.informativeText = """
        This changes a system-wide setting. Until this session ends, your Mac won’t sleep at all, even if you choose Sleep. A closed Mac can get hot and drain its battery, so don’t put it in a bag.

        macOS will ask for an administrator password. Cafe doesn’t see or store it, and asks again for every session.

        Cafe restores normal sleep when the session ends or Cafe quits. If your Mac loses power first, open Cafe again to check.
        """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Only one running Cafe manages closed-lid mode. Any other must not touch its files, its
    /// recovery record or the setting. macOS drops the lock when the process ends, even in a crash.
    /// Returns why closed-lid mode can't be used, or nil once this process manages it.
    @discardableResult
    private func claimLid() -> String? {
        guard lidLock == nil else { return nil }
        try? FileManager.default.createDirectory(at: supportFolder, withIntermediateDirectories: true)
        // Close-on-exec, so a caffeinate or osascript that outlives Cafe can't keep the lock.
        let lock = open(supportFolder.appendingPathComponent("lock").path,
                        O_RDWR | O_CREAT | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)
        guard lock >= 0 else {
            return errno == EWOULDBLOCK ? "Another open Cafe manages closed-lid mode" : "Closed-lid mode unavailable"
        }
        lidLock = lock
        recoverFromPreviousRun()
        return nil
    }

    private func enableLid() {
        guard active, lid == .off, !confirming else { return }
        if let problem = claimLid() {
            lidNote = problem
            return updateIcon()
        }
        guard lid == .off else { return } // an earlier session needs recovery first
        let session = sessionID
        confirming = true
        let confirmed = confirmLid()
        confirming = false
        // The timer can end the session while the warning is open.
        guard confirmed, active, sessionID == session, lid == .off else { return }

        let run = LidRun(in: supportFolder)
        lidRun = run
        lid = .requesting
        lidNote = nil
        updateIcon()
        readSleepDisabled { [weak self] value in
            guard let self, self.lidRun === run, self.lid == .requesting else { return }
            switch value {
            case true?: self.finishLid(note: nil) // already set by something else; leave it alone
            case false?: self.startLidHelper(run)
            case nil: self.finishLid(note: "Closed-lid mode unavailable")
            }
        }
    }

    private func startLidHelper(_ run: LidRun) {
        do {
            try FileManager.default.createDirectory(at: run.folder, withIntermediateDirectories: true)
            try Data().write(to: run.sessionFile)
            try Data().write(to: pendingFile)
            try runAsAdmin(run, [String(ProcessInfo.processInfo.processIdentifier), run.sessionFile.path])
            waitForLid(run)
        } catch {
            NSLog("Cafe could not start closed-lid mode: %@", error.localizedDescription)
            try? FileManager.default.removeItem(at: run.folder)
            try? FileManager.default.removeItem(at: pendingFile)
            finishLid(note: "Closed-lid mode unavailable")
        }
    }

    private func runAsAdmin(_ run: LidRun, _ arguments: [String]) throws {
        guard let script = Bundle.main.url(forResource: "lid-session", withExtension: "sh") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let source = try String(contentsOf: script, encoding: .utf8)
        // A file, unlike a pipe, can't block Cafe if a descendant keeps it open.
        try Data().write(to: run.outputFile)
        let output = try FileHandle(forWritingTo: run.outputFile)
        defer { try? output.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = Self.adminScript.flatMap { ["-e", $0] } + [source] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.adminRunEnded(run) }
        }
        try process.run()
        run.process = process
    }

    /// Reports closed-lid mode as on only once the system setting really changed.
    private func waitForLid(_ run: LidRun) {
        readSleepDisabled { [weak self] value in
            guard let self, self.lidRun === run, self.lid == .requesting, !run.ended else { return }
            if value == true {
                self.lid = .on
                self.updateIcon()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, self.lidRun === run, self.lid == .requesting, !run.ended else { return }
                    self.waitForLid(run)
                }
            }
        }
    }

    /// Returns immediately. The helper restores the setting and `adminRunEnded` confirms it.
    private func stopLid() {
        guard lid == .requesting || lid == .on, let run = lidRun else { return }
        guard let process = run.process else { return finishLid(note: nil) }
        run.cancelled = lid == .requesting
        lid = .stopping
        try? FileManager.default.removeItem(at: run.sessionFile)
        if run.cancelled { process.terminate() } // closes the password prompt
        updateIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.lidRun === run, !run.ended else { return }
            process.terminate()
            self.adminRunEnded(run)
        }
    }

    private func adminRunEnded(_ run: LidRun) {
        guard lidRun === run, !run.ended else { return }
        run.ended = true
        let output = (try? String(contentsOf: run.outputFile, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: run.folder)
        let previous = lid

        if previous != .recovering {
            // In both cases the helper changed nothing, so there is nothing to restore.
            let declined = output.contains("(-128)")
            if declined || output.trimmingCharacters(in: .whitespacesAndNewlines) == "existing" {
                try? FileManager.default.removeItem(at: pendingFile)
                sleepDisabled = declined ? sleepDisabled : true
                return finishLid(note: declined && previous == .requesting ? "Closed-lid permission not given" : nil)
            }
            lid = .stopping
        }
        updateIcon()
        // Permission may have been given just as the prompt was cancelled. Let that helper undo itself first.
        DispatchQueue.main.asyncAfter(deadline: .now() + (run.cancelled ? 1 : 0)) { [weak self] in
            self?.confirmRestored(run) { [weak self] in
                guard let self else { return }
                if previous == .on || run.interrupted {
                    self.finishLid(note: "Closed-lid mode stopped")
                    self.notify(title: "Closed-lid mode stopped", body: "Your Mac may sleep when you close the lid.")
                } else {
                    self.finishLid(note: previous == .requesting ? "Closed-lid mode unavailable" : nil)
                }
            }
        }
    }

    /// Waits a few seconds for the setting to read as normal; otherwise asks the user to restore it.
    private func confirmRestored(_ run: LidRun, attempts: Int = 10, then done: @escaping () -> Void) {
        readSleepDisabled { [weak self] value in
            guard let self, self.lidRun === run else { return }
            if value == false {
                try? FileManager.default.removeItem(at: self.pendingFile)
                done()
            } else if attempts > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.confirmRestored(run, attempts: attempts - 1, then: done)
                }
            } else {
                self.failLid()
            }
        }
    }

    private func finishLid(note: String?) {
        lidRun = nil
        lid = .off
        lidNote = active ? note : nil
        updateIcon()
        resolveQuit()
    }

    private func failLid() {
        let alreadyKnown = lid == .recovering
        lidRun = nil
        lid = .failed
        updateIcon()
        if !alreadyKnown && !quitPending {
            notify(title: "Normal sleep isn’t restored", body: "Choose Restore Normal Sleep from the Cafe menu.")
        }
        resolveQuit()
    }

    /// Asks for permission again, but only if the setting still needs to change.
    @objc private func restoreSleep() {
        guard lid == .failed else { return }
        let run = LidRun(in: supportFolder)
        lidRun = run
        lid = .recovering
        updateIcon()
        readSleepDisabled { [weak self] value in
            guard let self, self.lidRun === run else { return }
            if value == false {
                try? FileManager.default.removeItem(at: self.pendingFile)
                return self.finishLid(note: nil)
            }
            guard !self.quitPending else { return self.failLid() }
            do {
                try FileManager.default.createDirectory(at: run.folder, withIntermediateDirectories: true)
                try self.runAsAdmin(run, ["restore"])
            } catch {
                NSLog("Cafe could not restore sleep: %@", error.localizedDescription)
                try? FileManager.default.removeItem(at: run.folder)
                self.failLid()
            }
        }
    }

    /// Notices an earlier session that never confirmed its cleanup. Never prompts by itself.
    /// Call only while holding the lock, so nothing here can belong to a running Cafe.
    private func recoverFromPreviousRun() {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: supportFolder.path)) ?? [] {
            LidRun(leftover: name, in: supportFolder)?.removeLeftover()
        }
        guard files.fileExists(atPath: pendingFile.path) else { return }
        let run = LidRun(in: supportFolder)
        lidRun = run
        lid = .stopping
        confirmRestored(run) { [weak self] in self?.finishLid(note: nil) }
    }

    // MARK: - Reading the system setting (never changes it)

    private func refreshSleepDisabled() {
        readSleepDisabled { [weak self] value in
            guard let self else { return }
            // Something else turned the setting off, so closed-lid mode is no longer true.
            if self.lid == .on && value == false {
                self.lidRun?.interrupted = true
                self.stopLid()
            }
            self.updateIcon()
        }
    }

    private func readSleepDisabled(_ completion: @escaping (Bool?) -> Void) {
        pmsetQueue.async { [weak self] in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["-g"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            var value: Bool?
            if (try? process.run()) != nil {
                let timeout = DispatchWorkItem { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                timeout.cancel()
                for line in text.split(separator: "\n") {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    if fields.count == 2, fields[0] == "SleepDisabled" {
                        value = fields[1] == "1" ? true : (fields[1] == "0" ? false : nil)
                    }
                }
            }
            DispatchQueue.main.async {
                self?.sleepDisabled = value
                completion(value)
            }
        }
    }

    // MARK: - Menu

    private var lidStatus: String? {
        switch lid {
        case .off:
            if sleepDisabled == true { return "Sleep already disabled by system" }
            return active ? (lidNote ?? "Lid open only") : nil
        case .requesting: return "Waiting for closed-lid permission"
        case .on: return "Lid can be closed"
        case .stopping: return "Restoring normal sleep"
        case .failed: return "Couldn’t restore normal sleep"
        case .recovering: return "Restoring normal sleep"
        }
    }

    private func updateIcon() {
        let title: String
        if let timer = autoOffTimer {
            title = "Awake until " + DateFormatter.localizedString(from: timer.fireDate, dateStyle: .none, timeStyle: .short)
        } else if active {
            title = "Awake indefinitely"
        } else {
            title = startFailed ? "Couldn’t keep Mac awake" : "Cafe is off"
        }
        summary.title = [title, lidStatus].compactMap { $0 }.joined(separator: " · ")
        toggleItem.title = active ? "Stop Keeping Awake" : "Keep Awake Indefinitely"
        toggleItem.isEnabled = !quitPending
        for item in presetItems { item.isEnabled = !quitPending }

        switch lid {
        case .requesting: lidItem.title = "Cancel Closed-Lid Request"
        case .on: lidItem.title = "Stop Allowing Closed Lid"
        default: lidItem.title = "Allow Closed Lid for This Session…"
        }
        lidItem.state = lid == .on ? .on : .off
        lidItem.isEnabled = lid == .requesting || lid == .on || (lid == .off && active && sleepDisabled != true)
        restoreItem.isHidden = lid != .failed && lid != .recovering
        restoreItem.isEnabled = lid == .failed

        let name = lid == .failed ? "exclamationmark.triangle" : (active ? "cup.and.saucer.fill" : "cup.and.saucer")
        let image = NSImage(systemSymbolName: name, accessibilityDescription: summary.title)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = summary.title
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()
