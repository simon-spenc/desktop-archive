import AppKit
import SwiftUI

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
func lastRun() -> (date: Date, moved: Int)? {
    let logURL = URL(fileURLWithPath: archivePath).appendingPathComponent("archive.log")
    guard let text = try? String(contentsOf: logURL, encoding: .utf8),
          let line = text.split(separator: "\n").last(where: { $0.contains("\tRUN\t") }) else { return nil }
    let parts = line.split(separator: "\t")
    guard parts.count >= 3 else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    guard let date = f.date(from: String(parts[0])) else { return nil }
    let moved = parts[2].split(separator: " ").first.flatMap { Int($0.replacingOccurrences(of: "moved=", with: "")) } ?? 0
    return (date, moved)
}

func lastRunDescription() -> String {
    guard let r = lastRun() else { return "Not yet" }
    let files = r.moved == 1 ? "1 file" : "\(r.moved) files"
    return "\(formatTime(r.date, relativeDay: true)) · \(files)"
}

/// Read by desktop-archive.sh too (`defaults read com.simon.desktop-archive Notify`).
let notifyKey = "Notify"
var notifyEnabled: Bool { prefs.object(forKey: notifyKey) as? Bool ?? true }

func abbreviate(_ path: String) -> String {
    path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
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
                     sweeping ? "Sweeping…" : "Last run: " + lastRunDescription(),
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
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit", #selector(quit), "q"))
    }

    func item(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    // ---- Actions ----

    @objc func runNow() {
        guard !sweeping else { return }
        sweeping = true
        settings.refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runSweep()
            DispatchQueue.main.async {
                self.sweeping = false
                self.settings.refresh()
                if r.status != 0 { self.alert("The sweep reported a problem.", r.output) }
            }
        }
    }

    @objc func togglePause() { setScheduleEnabled(!scheduleLoaded) }

    func setScheduleEnabled(_ on: Bool) {
        if on == scheduleLoaded { return }
        if on {
            let r = shell(["/bin/launchctl", "bootstrap", "gui/\(uid)", schedulePlist])
            if r.status != 0 { alert("Couldn't resume the schedule.", r.output) }
        } else {
            let r = shell(["/bin/launchctl", "bootout", "gui/\(uid)/\(scheduleLabel)"])
            if r.status != 0 { alert("Couldn't pause the schedule.", r.output) }
        }
        settings.refresh()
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

    // ---- Settings window (SwiftUI) ----

    lazy var settings: SettingsModel = SettingsModel(app: self)
    var settingsWindow: NSWindow?

    @objc func openSettings() {
        settings.refresh()
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(model: settings))
            let w = NSWindow(contentViewController: host)
            w.title = "Desktop Archive Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            settingsWindow = w
            w.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        // Don't open with the hour field selected.
        DispatchQueue.main.async { self.settingsWindow?.makeFirstResponder(nil) }
    }

    @objc func showLog() {
        let log = URL(fileURLWithPath: archivePath).appendingPathComponent("archive.log")
        if FileManager.default.fileExists(atPath: log.path) {
            NSWorkspace.shared.open(log)
        } else {
            alert("No log yet.", "The log is created after the first sweep.")
        }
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

// ---- Settings UI ----

final class SettingsModel: ObservableObject {
    unowned let app: AppDelegate
    @Published var scheduleOn = true
    @Published var time = Date()
    @Published var notify = true
    @Published var location = ""
    @Published var lastRunText = ""
    @Published var sweeping = false

    init(app: AppDelegate) { self.app = app }

    func refresh() {
        scheduleOn = scheduleLoaded
        time = Calendar.current.date(bySettingHour: sweepHour, minute: sweepMinute, second: 0, of: Date()) ?? Date()
        notify = notifyEnabled
        location = archivePath
        lastRunText = lastRunDescription()
        sweeping = app.sweeping
    }

    var nextRunText: String {
        scheduleOn
            ? "Next sweep \(formatTime(nextOccurrence(), relativeDay: true).lowercasedFirst). Follows this Mac's time zone, and catches up after sleep."
            : "Automatic sweeps are off. Use Run Now, or the menu bar, to sweep by hand."
    }

    func setSchedule(_ on: Bool) { app.setScheduleEnabled(on) }

    func setTime(_ date: Date) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        prefs.set(c.hour ?? 16, forKey: hourKey)
        prefs.set(c.minute ?? 0, forKey: minuteKey)
        // The new time applies from now on: don't fire immediately just because it's earlier than the old one.
        prefs.set(Date(), forKey: lastScheduledKey)
        prefs.synchronize()
        time = date
    }

    func setNotify(_ on: Bool) {
        prefs.set(on, forKey: notifyKey)
        prefs.synchronize()
        notify = on
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Sweep the Desktop automatically",
                       isOn: Binding(get: { model.scheduleOn }, set: { model.setSchedule($0) }))
                DatePicker("Every day at",
                           selection: Binding(get: { model.time }, set: { model.setTime($0) }),
                           displayedComponents: .hourAndMinute)
                    .disabled(!model.scheduleOn)
            } header: {
                Text("Schedule")
            } footer: {
                Text(model.nextRunText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Archive") {
                LabeledContent("Location") {
                    HStack(spacing: 8) {
                        Text(abbreviate(model.location))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .help(model.location)
                        Button("Change…") { model.app.changeLocation(); model.refresh() }
                    }
                }
                Toggle("Notify me after each sweep",
                       isOn: Binding(get: { model.notify }, set: { model.setNotify($0) }))
            }

            Section("Activity") {
                LabeledContent("Last sweep", value: model.sweeping ? "Sweeping…" : model.lastRunText)
                HStack {
                    Button("Open Archive") { model.app.openArchive() }
                    Button("Show Log") { model.app.showLog() }
                    Spacer()
                    Button("Run Now") { model.app.runNow() }
                        .disabled(model.sweeping)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// Dev aid: render the Settings window to a PNG without the menu bar (no UI permissions needed).
//   DesktopArchive --snapshot-settings /tmp/settings.png [--dark]
if let i = CommandLine.arguments.firstIndex(of: "--snapshot-settings"), i + 1 < CommandLine.arguments.count {
    let out = CommandLine.arguments[i + 1]
    let d = AppDelegate()
    d.openSettings()
    if CommandLine.arguments.contains("--dark") { d.settingsWindow?.appearance = NSAppearance(named: .darkAqua) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    if let view = d.settingsWindow?.contentView?.superview,   // include the title bar
       let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
