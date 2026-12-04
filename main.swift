import AppKit

// Desktop Archive — one app, three modes:
//   DesktopArchive            -> menu bar controller (started at login)
//   DesktopArchive --tick     -> launchd runs this every few minutes; sweeps if the daily time has passed
//   DesktopArchive --sweep    -> run the sweep now, unconditionally, and exit
//
// Why --tick instead of launchd's StartCalendarInterval: launchd does not re-evaluate calendar
// times when the Mac changes time zone, so a "4 PM" job drifts (e.g. fires at 1 PM after flying
// east-to-west). Checking "is a sweep due?" in the current time zone on each tick avoids that.

let scheduleLabel = "com.simon.desktop-archive"
let home = FileManager.default.homeDirectoryForCurrentUser
let schedulePlist = home.appendingPathComponent("Library/LaunchAgents/\(scheduleLabel).plist").path
let prefs = UserDefaults.standard  // bundle id == com.simon.desktop-archive, the domain the script reads
let uid = String(getuid())
let sweepScript = Bundle.main.path(forResource: "desktop-archive", ofType: "sh")
    ?? (Bundle.main.bundlePath + "/Contents/Resources/desktop-archive.sh")

var archivePath: String {
    prefs.string(forKey: "ArchivePath") ?? home.appendingPathComponent("Documents/Desktop Archive").path
}

@discardableResult
func shell(_ args: [String]) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    p.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func runSweep() -> (status: Int32, output: String) {
    shell(["/bin/bash", sweepScript])
}

// ---- Schedule (stored in prefs, evaluated in the Mac's current time zone) ----

let hourKey = "SweepHour", minuteKey = "SweepMinute", lastScheduledKey = "LastScheduledSweep"
var sweepHour: Int { prefs.object(forKey: hourKey) as? Int ?? 16 }
var sweepMinute: Int { prefs.object(forKey: minuteKey) as? Int ?? 0 }

/// The latest scheduled sweep time at or before `now`.
func mostRecentOccurrence(before now: Date = Date()) -> Date {
    let cal = Calendar.current
    let today = cal.date(bySettingHour: sweepHour, minute: sweepMinute, second: 0, of: now) ?? now
    return today <= now ? today : (cal.date(byAdding: .day, value: -1, to: today) ?? today)
}

/// The next scheduled sweep time after `now`.
func nextOccurrence(after now: Date = Date()) -> Date {
    Calendar.current.date(byAdding: .day, value: 1, to: mostRecentOccurrence(before: now)) ?? now
}

func formatTime(_ date: Date, relativeDay: Bool = false) -> String {
    let f = DateFormatter()
    f.timeStyle = .short
    f.dateStyle = relativeDay ? .medium : .none
    f.doesRelativeDateFormatting = relativeDay
    return f.string(from: date)
}

func emit(_ r: (status: Int32, output: String)) -> Never {
    FileHandle.standardOutput.write(r.output.data(using: .utf8) ?? Data())
    exit(r.status)
}

// ---- Sweep mode: no UI, just run and exit ----
if CommandLine.arguments.contains("--sweep") {
    emit(runSweep())
}

// ---- Tick mode: sweep only if a scheduled time has passed since the last scheduled sweep ----
if CommandLine.arguments.contains("--tick") {
    let now = Date()
    guard let last = prefs.object(forKey: lastScheduledKey) as? Date else {
        // First tick after install: start counting from now rather than sweeping immediately.
        prefs.set(now, forKey: lastScheduledKey)
        prefs.synchronize()
        exit(0)
    }
    if last >= mostRecentOccurrence(before: now) { exit(0) }
    prefs.set(now, forKey: lastScheduledKey)   // record first so an overlapping tick won't double-sweep
    prefs.synchronize()
    emit(runSweep())
}

// ---- Menu bar mode ----

var scheduleLoaded: Bool {
    shell(["/bin/launchctl", "print", "gui/\(uid)/\(scheduleLabel)"]).status == 0
}

/// Last "RUN" line from archive.log, e.g. "2026-09-17 12:20:02\tRUN\tmoved=46 skipped=0"
func lastRunSummary() -> String {
    let logURL = URL(fileURLWithPath: archivePath).appendingPathComponent("archive.log")
    guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return "Last run: none yet" }
    guard let line = text.split(separator: "\n").last(where: { $0.contains("\tRUN\t") }) else { return "Last run: none yet" }
    let parts = line.split(separator: "\t")
    guard parts.count >= 3 else { return "Last run: unknown" }
    let when = String(parts[0].dropLast(3))
    let moved = parts[2].split(separator: " ").first.map { $0.replacingOccurrences(of: "moved=", with: "") } ?? "?"
    return "Last run: \(when) · moved \(moved)"
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    var sweeping = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "Desktop Archive") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "DA"
        }
        statusItem.button?.toolTip = "Desktop Archive"
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) { rebuildMenu() }

    func rebuildMenu() {
        menu.removeAllItems()
        let paused = !scheduleLoaded

        for text in ["Desktop Archive",
                     paused ? "Schedule: Paused" : "Schedule: Daily at " + formatTime(nextOccurrence()),
                     sweeping ? "Sweeping…" : lastRunSummary(),
                     "Archive: " + abbreviate(archivePath)] {
            let i = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        menu.items.last?.toolTip = archivePath

        menu.addItem(.separator())
        let run = item("Run Now", #selector(runNow), "r")
        run.isEnabled = !sweeping
        menu.addItem(run)
        menu.addItem(item(paused ? "Resume Schedule" : "Pause Schedule", #selector(togglePause), "p"))
        menu.addItem(.separator())
        menu.addItem(item("Open Archive Folder", #selector(openArchive), "o"))
        menu.addItem(item("Change Archive Location…", #selector(changeLocation), ""))
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit", #selector(quit), "q"))
    }

    func item(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    func abbreviate(_ path: String) -> String {
        path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
    }

    // ---- Actions ----

    @objc func runNow() {
        guard !sweeping else { return }
        sweeping = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runSweep()
            DispatchQueue.main.async {
                self.sweeping = false
                if r.status != 0 { self.alert("The sweep reported a problem.", r.output) }
            }
        }
    }

    @objc func togglePause() {
        if scheduleLoaded {
            let r = shell(["/bin/launchctl", "bootout", "gui/\(uid)/\(scheduleLabel)"])
            if r.status != 0 { alert("Couldn't pause the schedule.", r.output) }
        } else {
            let r = shell(["/bin/launchctl", "bootstrap", "gui/\(uid)", schedulePlist])
            if r.status != 0 { alert("Couldn't resume the schedule.", r.output) }
        }
    }

    @objc func openArchive() {
        try? FileManager.default.createDirectory(atPath: archivePath, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: archivePath))
    }

    @objc func changeLocation() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose where files swept off the Desktop should be archived."
        panel.directoryURL = URL(fileURLWithPath: archivePath).deletingLastPathComponent()
        guard panel.runModal() == .OK, let newURL = panel.url else { return }

        let oldPath = archivePath
        let newPath = newURL.path
        if newPath == oldPath { return }
        if newPath.hasPrefix(home.appendingPathComponent("Desktop").path) {
            alert("That folder is on the Desktop.", "The archive can't live inside the folder it sweeps. Choose somewhere else.")
            return
        }

        let fm = FileManager.default
        let contents = ((try? fm.contentsOfDirectory(atPath: oldPath)) ?? []).filter { !$0.hasPrefix(".") }
        var moveExisting = false
        if !contents.isEmpty {
            let a = NSAlert()
            a.messageText = "Move the existing archive too?"
            a.informativeText = "\(contents.count) item(s) are in the current archive folder:\n\(abbreviate(oldPath))\n\nMove them to the new location, or leave them and only send new files there?"
            a.addButton(withTitle: "Move Existing")
            a.addButton(withTitle: "Just Switch")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: moveExisting = true
            case .alertSecondButtonReturn: break
            default: return
            }
        }

        var failed: [String] = []
        if moveExisting {
            for name in contents {
                let src = URL(fileURLWithPath: oldPath).appendingPathComponent(name)
                let dst = newURL.appendingPathComponent(name)
                if fm.fileExists(atPath: dst.path) { failed.append(name + " (already exists there)"); continue }
                do { try fm.moveItem(at: src, to: dst) } catch { failed.append(name) }
            }
        }

        prefs.set(newPath, forKey: "ArchivePath")
        prefs.synchronize()

        if !failed.isEmpty {
            alert("Location changed, but some items stayed behind.",
                  "These are still in \(abbreviate(oldPath)):\n• " + failed.joined(separator: "\n• "))
        }
    }

    // ---- Settings window ----

    var settingsWindow: NSWindow?
    var timePicker: NSDatePicker!
    var nextRunLabel: NSTextField!

    @objc func openSettings() {
        if settingsWindow == nil {
            let title = NSTextField(labelWithString: "Run the daily sweep at:")
            timePicker = NSDatePicker()
            timePicker.datePickerStyle = .textFieldAndStepper
            timePicker.datePickerElements = .hourMinute
            timePicker.target = self
            timePicker.action = #selector(timeChanged(_:))
            nextRunLabel = NSTextField(labelWithString: "")
            nextRunLabel.textColor = .secondaryLabelColor
            let tzNote = NSTextField(wrappingLabelWithString:
                "Uses this Mac's current time zone, so the time stays the same when you travel. " +
                "If the Mac is asleep at that time, the sweep runs when it wakes.")
            tzNote.textColor = .secondaryLabelColor
            tzNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            tzNote.preferredMaxLayoutWidth = 300

            let row = NSStackView(views: [title, timePicker])
            row.orientation = .horizontal
            let stack = NSStackView(views: [row, nextRunLabel, tzNote])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 10
            stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Desktop Archive Settings"
            w.isReleasedWhenClosed = false
            w.contentView = stack
            w.setContentSize(stack.fittingSize)
            settingsWindow = w
        }
        timePicker.dateValue = Calendar.current.date(bySettingHour: sweepHour, minute: sweepMinute, second: 0, of: Date()) ?? Date()
        updateNextRunLabel()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func timeChanged(_ picker: NSDatePicker) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: picker.dateValue)
        prefs.set(c.hour ?? 16, forKey: hourKey)
        prefs.set(c.minute ?? 0, forKey: minuteKey)
        // The new time applies from now on: don't fire immediately just because it's earlier than the old one.
        prefs.set(Date(), forKey: lastScheduledKey)
        prefs.synchronize()
        updateNextRunLabel()
    }

    func updateNextRunLabel() {
        nextRunLabel.stringValue = scheduleLoaded
            ? "Next sweep: " + formatTime(nextOccurrence(), relativeDay: true)
            : "Schedule is paused (resume it from the menu)."
    }

    @objc func quit() { NSApp.terminate(nil) }

    func alert(_ message: String, _ info: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        a.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
