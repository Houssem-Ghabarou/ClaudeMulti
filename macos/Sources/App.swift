// ClaudeMulti for macOS - entry point, command line and window.

import SwiftUI
import Combine
import AppKit
import ServiceManagement

// ------------------------------------------------------------------ entry + command line
@main
enum Entry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let code = CLI.run(args) { exit(code) }
        ClaudeMultiApp.main()
    }
}

enum CLI {
    static func parse(_ argv: [String]) -> [String: String] {
        var map: [String: String] = [:]
        var i = 0
        while i < argv.count {
            let s = argv[i]
            if s.hasPrefix("-"), !s.hasPrefix("-psn_"), !s.hasPrefix("-NS"), !s.hasPrefix("-Apple") {
                let key = String(s.drop(while: { $0 == "-" }))
                var val = ""
                if i + 1 < argv.count && !argv[i + 1].hasPrefix("-") { i += 1; val = argv[i] }
                map[key] = val
            }
            i += 1
        }
        return map
    }

    /// nil: no command-line action, open the window.
    static func run(_ argv: [String]) -> Int32? {
        let a = parse(argv)
        if a["help"] != nil {
            print("""
            ClaudeMulti \(AppInfo.version) for macOS
              ClaudeMulti --profile Team                        open Claude Desktop for "Team"
              ClaudeMulti --profile Team --code --dir ~/proj    Claude Code for "Team" in ~/proj
              ClaudeMulti --profile Team --url "claude://..."   hand a login link to "Team"
              ClaudeMulti --profile Team --shortcut [--code]    Desktop shortcut with the profile's colour
              ClaudeMulti --list                                profiles and which are running
            """)
            return 0
        }
        if a["version"] != nil { print(AppInfo.version); return 0 }
        #if CLAUDEMULTI_DEV
        if let v = a["dev-login-item"] {         // tests only: on | off | (empty) = status
            if v == "on" { try? SMAppService.mainApp.register() }
            if v == "off" { try? SMAppService.mainApp.unregister() }
            print("login item status: \(SMAppService.mainApp.status.rawValue) (0 not registered, 1 enabled, 2 requires approval, 3 not found)")
            return 0
        }
        #endif
        if a["list"] != nil {
            let cfg = Config.load()
            let running = ClaudeProcs.runningDirs()
            print("profiles folder: \(cfg.root)")
            for n in Profiles.list(cfg.root) {
                let pid = running[Profiles.norm(Profiles.dir(cfg.root, n))]
                print("\(n)\t\(pid.map { "running (pid \($0))" } ?? "-")\tcode: \(Importer.pretty(Launcher.codeConfigDir(Profiles.dir(cfg.root, n))))")
            }
            return 0
        }
        guard let profile = a["profile"], !profile.isEmpty else { return nil }
        do {
            let cfg = Config.load()
            if cfg.root.isEmpty { throw AppError("No profiles folder set yet. Open \(AppInfo.name) first.") }
            if !Profiles.isValidName(profile) { throw AppError("Invalid profile name: " + profile) }
            let dir = Profiles.dir(cfg.root, profile)
            if a["shortcut"] != nil {
                ProfileStyle.assignMissing(root: cfg.root)
                print(try Shortcuts.forProfile(profile, profileDir: dir, code: a["code"] != nil))
                return 0
            }
            if a["code"] != nil {
                try Launcher.startCode(profileDir: dir, name: profile, workDir: a["dir"].flatMap { $0.isEmpty ? nil : $0 })
            } else {
                let url = a["url"].flatMap { $0.isEmpty ? nil : $0 }
                try Launcher.startDesktop(profileDir: dir, loginURL: url)
                if url == nil && cfg.routeLinks { ensureRouterRunning() }
            }
            return 0
        } catch {
            fail(error.localizedDescription)
            return 1
        }
    }

    /// The link router lives in the ClaudeMulti app: start it in the background if it isn't running.
    static func ensureRouterRunning() {
        guard let id = Bundle.main.bundleIdentifier, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).allSatisfy({ $0.processIdentifier == getpid() }) {
            _ = try? runTool("/usr/bin/open", ["-n", "-g", Bundle.main.bundlePath])   // this copy, as a new GUI instance
        }
    }

    static func fail(_ msg: String) {
        FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
        if isatty(2) == 0 {      // started from a Desktop shortcut: no terminal to show the error
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate(ignoringOtherApps: true)
            UI.error(msg)
        }
    }
}

// ------------------------------------------------------------------ app
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // claude:// links (only while a profile signs in, see LinkRouter)
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:withReply:)),
                                                     forEventClass: AppleEvents.GURL, andEventID: AppleEvents.GURL)
    }

    @objc func handleURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: AppleEvents.direct)?.stringValue else { return }
        LinkRouter.shared.handle(url: s)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let cfg = Config.load()
        LinkRouter.shared.start(enabled: cfg.routeLinks)
        StatusBar.shared.apply()
        AppDelegate.applyDockPolicy(cfg.hideDock && cfg.menuBar != "hidden", bringForward: false)
        #if CLAUDEMULTI_DEV
        // Tests only: CLAUDEMULTI_SNAPSHOT=/path.png saves the window and the menu-bar label as images.
        if let out = ProcessInfo.processInfo.environment["CLAUDEMULTI_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard let v = NSApp.windows.first(where: { $0.isVisible })?.contentView?.superview,
                      let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                StatusBar.shared.snapshot(to: (out as NSString).deletingPathExtension + "-menubar.png")
            }
        }
        #endif
    }

    /// Dock icon on/off. Off = a menu-bar app (only offered while the menu-bar item is shown).
    static func applyDockPolicy(_ hide: Bool, bringForward: Bool = true) {
        NSApp.setActivationPolicy(hide ? .accessory : .regular)
        if bringForward { DispatchQueue.main.async { WindowOpener.show() } }
    }

    // Opened again from Finder, Spotlight or the Dock while the window is closed: show it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { WindowOpener.show() }
        return true
    }

    // Keeps running after the window closes, so sign-in links still reach the profiles.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard LinkRouter.shared.claimed else { return .terminateNow }
        LinkRouter.shared.giveBack { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

struct ClaudeMultiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            ContentView(m: model)
        }
        .defaultSize(width: 900, height: 640)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

// ------------------------------------------------------------------ dialogs
enum UI {
    static func alert(_ msg: String, style: NSAlert.Style = .informational) {
        let a = NSAlert()
        a.messageText = AppInfo.name
        a.informativeText = msg
        a.alertStyle = style
        a.runModal()
    }
    static func info(_ msg: String) { alert(msg) }
    static func error(_ msg: String) { alert(msg, style: .warning) }

    static func confirm(_ msg: String, yes: String = "Yes", no: String = "No", destructive: Bool = false) -> Bool {
        let a = NSAlert()
        a.messageText = AppInfo.name
        a.informativeText = msg
        a.alertStyle = destructive ? .warning : .informational
        a.addButton(withTitle: yes)
        a.addButton(withTitle: no)
        if destructive { a.buttons[0].hasDestructiveAction = true }
        return a.runModal() == .alertFirstButtonReturn
    }

    static func prompt(_ title: String, _ msg: String, placeholder: String = "") -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        f.placeholderString = placeholder
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let v = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    static func pickFolder(_ msg: String, start: String?) -> String? {
        let p = NSOpenPanel()
        p.message = msg
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        if let s = start, FileManager.default.fileExists(atPath: s) { p.directoryURL = URL(fileURLWithPath: s) }
        return p.runModal() == .OK ? p.url?.path : nil
    }

    static func safe(_ f: () throws -> Void) {
        do { try f() } catch { UI.error(error.localizedDescription) }
    }
}

// ------------------------------------------------------------------ model
struct ProfileRow: Identifiable {
    let id: String          // profile name
    let running: Bool
    let code: String
    let folder: String
    let color: NSColor
}

enum SheetKind: Identifiable {
    case importer, settings, resume(String)
    var id: String {
        switch self {
        case .importer: return "import"
        case .settings: return "settings"
        case .resume(let n): return "resume-" + n
        }
    }
}

/// Shows the main window from AppKit code (menu bar, Dock), using SwiftUI's openWindow when it is closed.
enum WindowOpener {
    static var open: (() -> Void)?
    static weak var model: Model?

    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }), w.isVisible || w.isMiniaturized {
            w.deminiaturize(nil)
            w.makeKeyAndOrderFront(nil)
        } else {
            open?()
        }
    }
}

final class Model: ObservableObject {
    let cfg = Config.load()
    @Published var rows: [ProfileRow] = []
    @Published var selection: String?
    @Published var sheet: SheetKind?
    @Published var routeLinks: Bool
    @Published var menuBar: String
    @Published var hideDock: Bool
    @Published var openAtLogin: Bool
    @Published var shareInstructions: Bool
    private var running: [String: pid_t] = [:]
    private var scanning = false
    private var didFirstRun = false

    init() {
        routeLinks = cfg.routeLinks
        menuBar = cfg.menuBar
        hideDock = cfg.hideDock
        shareInstructions = cfg.shareInstructions
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    func dir(_ n: String) -> String { Profiles.dir(cfg.root, n) }
    var runningCount: Int { rows.filter { $0.running }.count }

    func reload() {
        ProfileStyle.assignMissing(root: cfg.root)
        rows = Profiles.list(cfg.root).map { n in
            ProfileRow(id: n, running: running[Profiles.norm(dir(n))] != nil,
                       code: Launcher.isLinked(dir(n)) ? Importer.pretty(Launcher.codeConfigDir(dir(n))) : "own",
                       folder: Importer.pretty(dir(n)), color: ProfileStyle.color(dir(n)))
        }
        if selection == nil || !rows.contains(where: { $0.id == selection }) { selection = rows.first?.id }
    }

    func scan() {
        if scanning { return }
        scanning = true
        DispatchQueue.global(qos: .utility).async {
            let r = ClaudeProcs.runningDirs()
            DispatchQueue.main.async {
                self.running = r
                self.reload()
                self.scanning = false
                // Ask "may ClaudeMulti control Claude?" now, not in the middle of a sign-in.
                if self.routeLinks && !r.isEmpty { AppleEvents.requestPermission() }
            }
        }
    }

    func scanSoon() { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.scan() } }

    /// Asks for the profiles folder the first time. ~/ClaudeProfiles is one click; another folder that
    /// already holds other things gets a ClaudeProfiles folder inside it (Profiles.rootFor).
    func firstRunIfNeeded() {
        guard cfg.root.isEmpty, !didFirstRun else { return }
        didFirstRun = true
        let def = (AppInfo.home as NSString).appendingPathComponent(Profiles.defaultFolderName)
        var root = def
        if !UI.confirm("Welcome to \(AppInfo.name).\n\nYour Claude profiles (for example Team, Perso) will be kept in \(Importer.pretty(def)), one sub-folder per profile. Each runs as its own Claude, with its own account.",
                       yes: "Use \(Importer.pretty(def))", no: "Choose another folder…"),
           let p = UI.pickFolder("Choose where to keep your Claude profiles. If the folder already holds other files, a \(Profiles.defaultFolderName) folder is made inside it.", start: AppInfo.home) {
            root = Profiles.rootFor(picked: p)
        }
        useRoot(root)
    }

    /// Switches to a profiles folder, creating it if needed.
    func useRoot(_ root: String) {
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        cfg.root = root
        cfg.save()
        selection = nil
        reload()
    }

    func selected() -> String? {
        if let s = selection { return s }
        UI.info("Select a profile first (or create one with New profile).")
        return nil
    }

    // ---- actions

    func changeFolder() {
        guard let p = UI.pickFolder("Choose the folder where Claude profiles are stored. If it already holds other files, a \(Profiles.defaultFolderName) folder is made inside it.", start: cfg.root) else { return }
        let root = Profiles.rootFor(picked: p)
        if root != p { UI.info("That folder holds other files, so profiles go in a folder of their own:\n\(Importer.pretty(root))") }
        useRoot(root)
        scan()
    }

    func newProfile() {
        guard let name = UI.prompt("New profile", "Profile name (for example Team, Perso, Client1).\nLetters, digits, space, - and _ only.") else { return }
        UI.safe {
            if !Profiles.isValidName(name) { throw AppError("Invalid name: '\(name)'") }
            let d = dir(name)
            if Profiles.isProfile(d) { throw AppError("Profile '\(name)' already exists.") }
            try Profiles.ensure(d)
            reload()
            selection = name
            if UI.confirm("Profile '\(name)' created.\n\nOpen Claude for it now and sign in with the account you want for this profile?") {
                try Launcher.startDesktop(profileDir: d, loginURL: nil)
                scanSoon()
            }
        }
    }

    func launch(_ n: String? = nil) {
        guard let n = n ?? selected() else { return }
        UI.safe { try Launcher.startDesktop(profileDir: dir(n), loginURL: nil); scanSoon() }
    }

    /// Starts every profile, half a second apart, without blocking the window.
    func launchAll() {
        let names = Profiles.list(cfg.root)
        UI.safe {
            _ = try Launcher.claudeAppURL()            // one clear error instead of one per profile
            for (i, n) in names.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(i)) {
                    try? Launcher.startDesktop(profileDir: self.dir(n), loginURL: nil)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(names.count) + 2) { self.scan() }
        }
    }

    func codeTerminal() {
        guard let n = selected() else { return }
        guard let p = UI.pickFolder("Project folder to open Claude Code in, for profile '\(n)'.", start: Launcher.lastCodeDir(dir(n))) else { return }
        UI.safe { try Launcher.startCode(profileDir: dir(n), name: n, workDir: p) }
    }

    func resume() { if let n = selected() { sheet = .resume(n) } }

    func shortcut(code: Bool) {
        guard let n = selected() else { return }
        UI.safe {
            let p = try Shortcuts.forProfile(n, profileDir: dir(n), code: code)
            UI.info("Shortcut created:\n\(Importer.pretty(p))\n\n" +
                    (code ? "It opens Claude Code in the last folder you used with this profile.\n\n" : "") +
                    "Tip: drag it into the Dock. Its colour shows which profile it is, and one click opens that profile (or brings it to the front).")
        }
    }

    /// Sets the profile's colour (its shortcuts and the menu bar follow).
    func setColor(_ n: String, _ i: Int) {
        UI.safe {
            try ProfileStyle.setColorIndex(dir(n), i)
            Shortcuts.refreshIcons(n, profileDir: dir(n))
            reload()
            StatusBar.shared.refresh()
        }
    }

    func pasteLink() {
        guard let n = selected() else { return }
        guard let u = UI.prompt("Send login link to profile",
                                "Google sign-in links are normally sent to the right profile automatically.\n\nIf one still went to your main Claude, copy the claude:// link from the browser page and paste it here to send it to '\(n)'.",
                                placeholder: "claude://...") else { return }
        UI.safe {
            if !u.lowercased().hasPrefix("claude://") { throw AppError("The link must start with claude://") }
            try Launcher.startDesktop(profileDir: dir(n), loginURL: u)
            scanSoon()
        }
    }

    func openFolder() {
        guard let n = selected() else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: dir(n)))
    }

    func delete() {
        guard let n = selected() else { return }
        let d = dir(n)
        UI.safe {
            guard Profiles.isProfile(d) else { throw AppError("'\(n)' is not a ClaudeMulti profile folder, so it is not deleted.") }
            if ClaudeProcs.runningDirs()[Profiles.norm(d)] != nil { throw AppError("Quit the '\(n)' Claude window first.") }
            let login = Launcher.ownKeychainLogin(d)       // its Claude Code sign-in, if any
            let a = NSAlert()
            a.messageText = "Delete profile '\(n)'?"
            a.informativeText = "Its folder (Claude login, settings, local data) goes to the Trash.\n\(Importer.pretty(d))"
            a.alertStyle = .warning
            a.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
            a.addButton(withTitle: "Cancel")
            if login != nil {
                a.showsSuppressionButton = true
                a.suppressionButton?.title = "Also sign out its Claude Code (remove its login from the Keychain)"
                a.suppressionButton?.state = .on
            }
            guard a.runModal() == .alertFirstButtonReturn else { return }
            try FileManager.default.trashItem(at: URL(fileURLWithPath: d), resultingItemURL: nil)
            Shortcuts.removeForProfile(n)
            if let svc = login, a.suppressionButton?.state == .on {
                do { try Launcher.removeKeychainLogin(svc) } catch {
                    UI.error("The profile is in the Trash, but its Claude Code login could not be removed from the Keychain.\nYou can delete '\(svc)' in Keychain Access.")
                }
            }
            selection = nil
            reload()
        }
    }

    func setRouteLinks(_ on: Bool) {
        routeLinks = on
        cfg.routeLinks = on
        cfg.save()
        LinkRouter.shared.setEnabled(on)
    }

    func setShareInstructions(_ on: Bool) {
        shareInstructions = on
        cfg.shareInstructions = on
        cfg.save()
    }

    func setMenuBar(_ v: String) {
        menuBar = v
        cfg.menuBar = v
        cfg.save()
        if v == "hidden" && hideDock { setHideDock(false) }   // keep one way to reach the app
        StatusBar.shared.apply()
    }

    func setHideDock(_ on: Bool) {
        let on = on && menuBar != "hidden"
        hideDock = on
        cfg.hideDock = on
        cfg.save()
        AppDelegate.applyDockPolicy(on)
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            UI.error("Could not change Open at login: \(error.localizedDescription)")
        }
        let st = SMAppService.mainApp.status
        openAtLogin = st == .enabled
        if on && st == .requiresApproval {
            UI.info("Allow ClaudeMulti in System Settings › General › Login Items.")
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}

// ------------------------------------------------------------------ main window
let accent = Color(red: 204 / 255, green: 98 / 255, blue: 64 / 255)

struct ContentView: View {
    @ObservedObject var m: Model
    @Environment(\.openWindow) private var openWindow
    private let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppInfo.name).font(.system(size: 22, weight: .semibold)).foregroundColor(accent)
                    Text("Run several Claude Desktop and Claude Code accounts side by side").foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(accent.opacity(0.08))

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Profiles folder:  " + Importer.pretty(m.cfg.root)).lineLimit(1).truncationMode(.middle)
                        .frame(height: 24)
                    Table(m.rows, selection: $m.selection) {
                        TableColumn("Profile") { r in
                            HStack(spacing: 6) {
                                Circle().fill(Color(nsColor: r.color)).frame(width: 10, height: 10)
                                Text(r.id).foregroundColor(r.running ? .green : .primary).fontWeight(r.running ? .semibold : .regular)
                            }
                        }
                        TableColumn("Desktop") { r in Text(r.running ? "Running" : "–").foregroundColor(r.running ? .green : .secondary) }
                            .width(min: 60, ideal: 70, max: 90)
                        TableColumn("Claude Code") { r in Text(r.code).lineLimit(1).truncationMode(.middle) }
                        TableColumn("Folder") { r in Text(r.folder).lineLimit(1).truncationMode(.middle) }
                    }
                    .contextMenu(forSelectionType: String.self, menu: { ids in
                        if let n = ids.first {
                            Button("Launch Claude") { m.launch(n) }
                            Menu("Colour") {
                                let current = ProfileStyle.colorIndex(m.dir(n))
                                ForEach(0..<ProfileStyle.palette.count, id: \.self) { i in
                                    Toggle(isOn: Binding(get: { current == i }, set: { _ in m.setColor(n, i) })) {
                                        Label { Text(ProfileStyle.names[i]) } icon: { Image(nsImage: ProfileStyle.dot(ProfileStyle.palette[i], size: 12)) }
                                    }
                                }
                            }
                        }
                    }, primaryAction: { ids in
                        if let n = ids.first { m.launch(n) }
                    })
                    Text("Right-click a profile to choose its colour. Shortcuts and the menu bar use it.")
                        .font(.caption).foregroundColor(.secondary)
                }
                buttons.frame(width: 190)
            }
            .padding(12)

            HStack {
                Text("\(AppInfo.name) \(AppInfo.version)   -   \(m.rows.count) profile(s), \(m.runningCount) running   -   Not affiliated with Anthropic.")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .frame(minWidth: 820, minHeight: 600)
        .onAppear {
            WindowOpener.open = { openWindow(id: "main") }
            WindowOpener.model = m
            // Next run-loop turn: AppKit refuses NSAlert.runModal inside SwiftUI's view update
            // (it returns at once, which read as "No" and quit the app on first launch).
            DispatchQueue.main.async { m.firstRunIfNeeded(); m.reload(); m.scan() }
        }
        .onReceive(timer) { _ in m.scan() }
        .sheet(item: $m.sheet) { s in
            switch s {
            case .importer: ImportSheet(m: m)
            case .settings: SettingsSheet(m: m)
            case .resume(let n): ResumeSheet(profileDir: m.dir(n), name: n)
            }
        }
    }

    private func button(_ title: String, prominent: Bool = false, _ action: @escaping () -> Void) -> some View {
        Group {
            if prominent {
                Button(action: action) { Text(title).fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(accent)
            } else {
                Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            }
        }
        .controlSize(.large)
    }

    private var buttons: some View {
        VStack(spacing: 6) {
            button("Change folder…") { m.changeFolder() }
            Divider().padding(.vertical, 4)
            button("New profile…") { m.newProfile() }
            button("Launch Claude", prominent: true) { m.launch() }
            button("Claude Code terminal…") { m.codeTerminal() }
            button("Resume old chat…") { m.resume() }
            button("Launch all") { m.launchAll() }
            Divider().padding(.vertical, 4)
            button("Import existing…") { m.sheet = .importer }
            button("Desktop shortcut") { m.shortcut(code: false) }
            button("Terminal shortcut") { m.shortcut(code: true) }
            button("Paste login link…") { m.pasteLink() }
            button("Open folder") { m.openFolder() }
            button("Delete profile…") { m.delete() }
            Spacer(minLength: 8)
            button("Settings…") { m.sheet = .settings }
        }
    }
}

// ------------------------------------------------------------------ import sheet
struct ImportRow: Identifiable {
    let id = UUID()
    var checked: Bool
    var name: String
    let found: FoundConfig
    let already: Bool
}

struct ImportSheet: View {
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ImportRow] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("These Claude Code setups were found. Tick the ones to use as profiles. Nothing is copied: the profile links to the existing folder, so your login and old chats stay, and your own launcher scripts and aliases keep working. You can rename a profile here.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Launcher scripts scanned in:  " + Importer.pretty(m.cfg.scanFolder)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Scan another folder…") {
                    if let p = UI.pickFolder("Folder with your Claude launcher scripts (.sh, .command, .zsh) that set CLAUDE_CONFIG_DIR.", start: m.cfg.scanFolder) {
                        m.cfg.scanFolder = p; m.cfg.save(); fill()
                    }
                }
            }
            HStack {
                Text("").frame(width: 24)
                Text("Profile name").frame(width: 140, alignment: .leading)
                Text("Claude Code folder").frame(maxWidth: .infinity, alignment: .leading)
                Text("Chats").frame(width: 50, alignment: .trailing)
                Text("Last used").frame(width: 120, alignment: .leading)
                Text("Found in").frame(width: 150, alignment: .leading)
            }.font(.caption).foregroundColor(.secondary).padding(.horizontal, 8)
            List {
                ForEach($items) { $r in
                    HStack {
                        Toggle("", isOn: $r.checked).labelsHidden().frame(width: 24)
                        TextField("", text: $r.name).frame(width: 140)
                        Text(Importer.pretty(r.found.dir)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(r.found.sessions)").frame(width: 50, alignment: .trailing)
                        Text(r.found.last.map { fmt.string(from: $0) } ?? "-").frame(width: 120, alignment: .leading)
                        Text(r.found.source + (r.already ? " (already linked)" : "")).lineLimit(1).frame(width: 150, alignment: .leading)
                    }
                    .foregroundColor(r.already ? .secondary : .primary)
                }
                if items.isEmpty { Text("No Claude Code setups found.").foregroundColor(.secondary) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import selected") { doImport() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 860, height: 460)
        .onAppear(perform: fill)
    }

    private var fmt: DateFormatter { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }

    private func fill() {
        var isDir: ObjCBool = false
        if m.cfg.scanFolder.isEmpty || !(FileManager.default.fileExists(atPath: m.cfg.scanFolder, isDirectory: &isDir) && isDir.boolValue) {
            m.cfg.scanFolder = AppInfo.home + "/Desktop"
        }
        items = Importer.detect(scanFolder: m.cfg.scanFolder).map { f in
            let d = m.dir(f.name)
            let already = FileManager.default.fileExists(atPath: d) && Launcher.codeConfigDir(d) == f.dir
            return ImportRow(checked: f.dir != Launcher.defaultConfig && !already, name: f.name, found: f, already: already)
        }
    }

    private func doImport() {
        let chosen = items.filter { $0.checked }
        if chosen.isEmpty { UI.info("Tick at least one setup."); return }
        var names = Set<String>()
        for r in chosen {
            let n = r.name.trimmingCharacters(in: .whitespaces)
            if !Profiles.isValidName(n) { UI.error("Invalid profile name: \(n)\nLetters, digits, space, - and _ only."); return }
            if !names.insert(n.lowercased()).inserted { UI.error("Two rows use the name '\(n)'. Rename one."); return }
        }
        var imported = 0
        UI.safe {
            for r in chosen {
                let n = r.name.trimmingCharacters(in: .whitespaces)
                let d = m.dir(n)
                if Launcher.isLinked(d) || FileManager.default.fileExists(atPath: d + "/claude-code") {
                    if !UI.confirm("Profile '\(n)' already has a Claude Code setup (\(Importer.pretty(Launcher.codeConfigDir(d)))).\n\nSwitch it to \(Importer.pretty(r.found.dir))? The old one is not deleted.") { continue }
                }
                try Launcher.linkCodeConfig(d, r.found.dir)
                imported += 1
            }
        }
        m.reload()
        dismiss()
        if imported > 0 {
            UI.info("\(imported) profile(s) linked to existing Claude Code setups.\n\nUse 'Resume old chat…' to open an old chat, or 'Launch Claude' to sign in to the desktop app for that profile.")
        }
    }
}

// ------------------------------------------------------------------ resume sheet
struct ResumeSheet: View {
    let profileDir: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var projects: [ProjectInfo] = []
    @State private var sel: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Projects where profile '\(name)' used Claude Code  (\(Importer.pretty(Launcher.codeConfigDir(profileDir)))).\nPick one: Claude Code opens in that folder and lets you choose an old chat to continue.")
                .fixedSize(horizontal: false, vertical: true)
            Table(projects, selection: $sel) {
                TableColumn("Project folder") { p in
                    Text(Importer.pretty(p.cwd) + (FileManager.default.fileExists(atPath: p.cwd) ? "" : "   (folder missing)"))
                        .foregroundColor(FileManager.default.fileExists(atPath: p.cwd) ? .primary : .secondary)
                }
                TableColumn("Chats") { p in Text("\(p.sessions)") }.width(60)
                TableColumn("Last used") { p in Text(fmt.string(from: p.last)) }.width(140)
            }
            .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { _ in open("--resume") })
            if projects.isEmpty { Text("No Claude Code chats yet for this profile.").foregroundColor(.secondary) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Pick a chat…") { open("--resume") }
                Button("Continue last chat") { open("--continue") }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 780, height: 460)
        .onAppear {
            projects = Importer.projects(Launcher.codeConfigDir(profileDir))
            sel = projects.first?.cwd
        }
    }

    private var fmt: DateFormatter { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }

    private func open(_ arg: String) {
        guard let c = sel else { return }
        UI.safe {
            if !FileManager.default.fileExists(atPath: c) { throw AppError("This folder no longer exists:\n" + c) }
            try Launcher.startCode(profileDir: profileDir, name: name, workDir: c, claudeArgs: arg)
            dismiss()
        }
    }
}

// ------------------------------------------------------------------ settings
struct SettingsSheet: View {
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings").font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Send Google sign-in links to the right profile", isOn: Binding(get: { m.routeLinks }, set: { m.setRouteLinks($0) }))
                Text("While a profile waits for a browser sign-in, ClaudeMulti briefly takes claude:// links, gives the link to that profile, then hands claude:// back to Claude. ClaudeMulti must be running.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Claude Code profiles use my global instructions (~/.claude/CLAUDE.md)", isOn: Binding(get: { m.shareInstructions }, set: { m.setShareInstructions($0) }))
                Text("A profile's Claude Code has its own settings folder, so it would not read ~/.claude/CLAUDE.md or ~/.claude/rules. When on, ClaudeMulti imports them into the profile each time it opens Claude Code. Nothing in ~/.claude is changed.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Picker("Menu bar", selection: Binding(get: { m.menuBar }, set: { m.setMenuBar($0) })) {
                Text("Colour and profile name").tag("name")
                Text("Colour only").tag("dot")
                Text("Hidden").tag("hidden")
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 320)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Hide Dock icon (use the menu bar)", isOn: Binding(get: { m.hideDock }, set: { m.setHideDock($0) }))
                    .disabled(m.menuBar == "hidden")
                Toggle("Open ClaudeMulti at login", isOn: Binding(get: { m.openAtLogin }, set: { m.setOpenAtLogin($0) }))
                Text("Keeps sign-in links and the menu bar working after a restart.")
                    .font(.caption).foregroundColor(.secondary)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(.checkbox)
        .padding(20)
        .frame(width: 480)
    }
}

// ------------------------------------------------------------------ menu bar: which Claude is in front
//
// All Claude windows share Claude's Dock icon, so the menu bar shows the profile of the Claude window
// you are using, in its colour ("● Team", or just "●"). Its menu switches between profiles and sets
// their colours.
final class StatusBar: NSObject, NSMenuDelegate {
    static let shared = StatusBar()
    private var item: NSStatusItem?
    private var shownPid: pid_t?
    private var observing = false

    /// Shows, restyles or removes the menu-bar item according to the settings.
    func apply() {
        if !observing {
            observing = true
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == AppInfo.claudeBundleID else { return }
                self?.shownPid = app.processIdentifier
                self?.refresh()
            }
            if let f = NSWorkspace.shared.frontmostApplication, f.bundleIdentifier == AppInfo.claudeBundleID { shownPid = f.processIdentifier }
        }
        if Config.load().menuBar == "hidden" {
            if let it = item { NSStatusBar.system.removeStatusItem(it) }
            item = nil
            return
        }
        if item == nil {
            let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu()
            menu.delegate = self
            it.menu = menu
            it.button?.toolTip = "ClaudeMulti: the Claude profile in front"
            item = it
        }
        refresh()
    }

    /// Name and colour of a running Claude: its profile, or "Main" for the normal Claude.
    static func label(for pid: pid_t) -> (String, NSColor)? {
        guard let inst = ClaudeProcs.instances().first(where: { $0.pid == pid }) else { return nil }
        guard let d = inst.userDataDir else { return ("Main", ProfileStyle.mainColor) }
        return ((d as NSString).lastPathComponent, ProfileStyle.color(d))
    }

    func refresh() {
        guard let button = item?.button else { return }
        let style = Config.load().menuBar
        let font = NSFont.menuBarFont(ofSize: 0)
        let title = NSMutableAttributedString()
        if let pid = shownPid, let (name, color) = StatusBar.label(for: pid) {
            title.append(NSAttributedString(string: "\u{25CF}", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: font.pointSize + 1)]))
            if style == "name" { title.append(NSAttributedString(string: " " + name, attributes: [.font: font])) }
            button.toolTip = "ClaudeMulti: \(name) is in front"
        } else {
            title.append(NSAttributedString(string: "\u{2733}\u{FE0E}", attributes: [.font: font]))   // no Claude used yet
        }
        button.attributedTitle = title
    }

    #if CLAUDEMULTI_DEV
    func snapshot(to path: String) {
        guard let b = item?.button, let rep = b.bitmapImageRepForCachingDisplay(in: b.bounds) else { return }
        b.cacheDisplay(in: b.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    #endif

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = Config.load()
        let running = ClaudeProcs.runningDirs()
        let names = Profiles.list(cfg.root)

        let header = NSMenuItem(title: names.isEmpty ? "No profiles yet" : "Open a profile", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for n in names {
            let d = Profiles.dir(cfg.root, n)
            let pid = running[Profiles.norm(d)]
            let mi = NSMenuItem(title: n, action: #selector(open(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = d
            mi.image = ProfileStyle.dot(ProfileStyle.color(d), size: 12)
            if pid == nil { mi.attributedTitle = NSAttributedString(string: n + "  ·  not running", attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor]) }
            if let p = pid, p == shownPid { mi.state = .on }
            menu.addItem(mi)
        }

        if !names.isEmpty {
            menu.addItem(.separator())
            let colours = NSMenuItem(title: "Profile colours", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for n in names {
                let d = Profiles.dir(cfg.root, n)
                let pi = NSMenuItem(title: n, action: nil, keyEquivalent: "")
                pi.image = ProfileStyle.dot(ProfileStyle.color(d), size: 12)
                let swatches = NSMenu()
                let current = ProfileStyle.colorIndex(d)
                for (i, c) in ProfileStyle.palette.enumerated() {
                    let ci = NSMenuItem(title: ProfileStyle.names[i], action: #selector(setColour(_:)), keyEquivalent: "")
                    ci.target = self
                    ci.representedObject = [n, String(i)]
                    ci.image = ProfileStyle.dot(c, size: 12)
                    ci.state = i == current ? .on : .off
                    swatches.addItem(ci)
                }
                pi.submenu = swatches
                sub.addItem(pi)
            }
            colours.submenu = sub
            menu.addItem(colours)
        }

        menu.addItem(.separator())
        let show = NSMenuItem(title: "Show ClaudeMulti", action: #selector(showApp), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(NSMenuItem(title: "Quit ClaudeMulti", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func open(_ sender: NSMenuItem) {
        guard let d = sender.representedObject as? String else { return }
        UI.safe { try Launcher.startDesktop(profileDir: d, loginURL: nil) }
    }

    @objc private func setColour(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String], v.count == 2, let i = Int(v[1]) else { return }
        if let m = WindowOpener.model { m.setColor(v[0], i); return }
        let d = Profiles.dir(Config.load().root, v[0])
        try? ProfileStyle.setColorIndex(d, i)
        Shortcuts.refreshIcons(v[0], profileDir: d)
        refresh()
    }

    @objc private func showApp() { WindowOpener.show() }

    @objc private func showSettings() {
        WindowOpener.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { WindowOpener.model?.sheet = .settings }
    }
}
