// ClaudeMulti for macOS - core logic (no UI).
//
// Same idea as the Windows app (src/ClaudeMulti.cs): each profile is a folder.
// Claude Desktop is started with --user-data-dir=<profile>, Claude Code with
// CLAUDE_CONFIG_DIR=<profile>/claude-code, so every profile has its own account.
//
// macOS differences, all measured on a real Mac (see macos/spike/FINDINGS.md):
//  - Claude has no per-folder single-instance lock when started with arguments, so
//    starting a profile twice runs two Claudes on one folder. We check first and bring
//    the running one to the front instead.
//  - Running profiles are read from each process's arguments with sysctl (not ps), so
//    folders with spaces work.
//  - A claude:// link is an Apple Event, not a command-line argument. We send it to the
//    exact process (by pid) that should get it.

import AppKit
import Carbon
import CryptoKit
import Darwin

struct AppError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum AppInfo {
    static let name = "ClaudeMulti"
    /// From the app's Info.plist (macos/build.sh sets it from the release tag). "dev" outside an app bundle (tests).
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static let repoURL = "https://github.com/Houssem-Ghabarou/ClaudeMulti"
    static let claudeBundleID = "com.anthropic.claudefordesktop"

    static var home: String {
        #if CLAUDEMULTI_DEV
        // Tests only (macos/test.sh builds with -D CLAUDEMULTI_DEV): never read the real home folder.
        if let h = ProcessInfo.processInfo.environment["CLAUDEMULTI_HOME"] { return h }
        #endif
        return NSHomeDirectory()
    }
    static var bundleID: String { Bundle.main.bundleIdentifier ?? "io.github.houssem-ghabarou.ClaudeMulti" }
    static var dataDir: String { home + "/Library/Application Support/ClaudeMulti" }
    static var logFile: String { home + "/Library/Logs/ClaudeMulti/ClaudeMulti.log" }

    static func log(_ s: String) {
        let line = ISO8601DateFormatter().string(from: Date()) + " " + s + "\n"
        let dir = (logFile as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let h = FileHandle(forWritingAtPath: logFile) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(toFile: logFile, atomically: true, encoding: .utf8)
        }
    }
}

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
func expandTilde(_ p: String) -> String { (p as NSString).expandingTildeInPath }

@discardableResult
func runTool(_ path: String, _ args: [String], capture: Bool = false) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = capture ? out : FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    let data = capture ? out.fileHandleForReading.readDataToEndOfFile() : Data()
    p.waitUntilExit()
    if p.terminationStatus != 0 { throw AppError("\((path as NSString).lastPathComponent) failed (exit \(p.terminationStatus)).") }
    return String(decoding: data, as: UTF8.self)
}

// ------------------------------------------------------------------ config
final class Config {
    var root = ""
    var scanFolder = ""
    var routeLinks = true      // forward Google sign-in links to the profile that asked for them
    var menuBar = "name"       // menu-bar label: "name" (colour + name), "dot" (colour only), "hidden"
    var hideDock = false       // menu-bar only, like a utility (only while the menu bar is shown)
    var shareInstructions = true   // Claude Code profiles also load ~/.claude/CLAUDE.md (and rules)

    static var filePath: String { AppInfo.dataDir + "/config.ini" }

    static func load() -> Config {
        let c = Config()
        guard let text = try? String(contentsOfFile: filePath, encoding: .utf8) else { return c }
        for line in text.split(whereSeparator: \.isNewline) {
            guard let i = line.firstIndex(of: "=") else { continue }
            let k = line[..<i].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            switch k {
            case "root": c.root = v
            case "scanFolder": c.scanFolder = v
            case "routeLinks": c.routeLinks = v != "0"
            case "menuBar": c.menuBar = ["name", "dot", "hidden"].contains(v) ? v : "name"
            case "hideDock": c.hideDock = v == "1"
            case "shareInstructions": c.shareInstructions = v != "0"
            default: break
            }
        }
        return c
    }

    func save() {
        try? FileManager.default.createDirectory(atPath: AppInfo.dataDir, withIntermediateDirectories: true)
        let s = "root=\(root)\nscanFolder=\(scanFolder)\nrouteLinks=\(routeLinks ? "1" : "0")\n" +
                "menuBar=\(menuBar)\nhideDock=\(hideDock ? "1" : "0")\nshareInstructions=\(shareInstructions ? "1" : "0")\n"
        try? s.write(toFile: Config.filePath, atomically: true, encoding: .utf8)
    }
}

// ------------------------------------------------------------------ profiles
enum Profiles {
    static func isValidName(_ n: String) -> Bool {
        n.range(of: #"^[A-Za-z0-9][A-Za-z0-9 _\-]{0,40}$"#, options: .regularExpression) != nil
    }

    static func dir(_ root: String, _ name: String) -> String { (root as NSString).appendingPathComponent(name) }

    /// Hidden file that marks a folder as a ClaudeMulti profile.
    static let marker = ".claudemulti-profile"
    /// Files only a profile has: the marker, ClaudeMulti's own files, or Claude Desktop's data
    /// ("Local State"). The others keep profiles made before the marker existed.
    static let evidence = [marker, "claude-code", "claude-code-link.txt", "claude-code-start.command", "code-last-dir.txt", "Local State"]

    static func isProfile(_ dir: String) -> Bool {
        evidence.contains { FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent($0)) }
    }

    /// Profiles in root. Other sub-folders (projects, notes...) are never listed, changed or deleted.
    static func list(_ root: String) -> [String] {
        guard !root.isEmpty, let items = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        return items.filter { n in
            var isDir: ObjCBool = false
            return isValidName(n) && FileManager.default.fileExists(atPath: dir(root, n), isDirectory: &isDir) && isDir.boolValue
                && isProfile(dir(root, n))
        }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Creates the profile folder (or adopts an empty one) and marks it. Refuses a folder that already
    /// holds other things, so Claude data never lands in an unrelated folder.
    static func ensure(_ dir: String) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir) && !isProfile(dir) {
            let visible = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }
            if !visible.isEmpty {
                throw AppError("'\((dir as NSString).lastPathComponent)' is an existing folder, not a ClaudeMulti profile:\n\(dir)\n\nPick another name.")
            }
        }
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: (dir as NSString).appendingPathComponent(marker)) {
            try Data("ClaudeMulti profile folder\n".utf8).write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(marker)))
        }
    }

    static let defaultFolderName = "ClaudeProfiles"

    /// The profiles folder to use when the user picks `picked`: the folder itself when it is empty or
    /// already holds profiles, otherwise a ClaudeProfiles folder inside it, so profiles never mix with
    /// other files.
    static func rootFor(picked: String) -> String {
        let visible = ((try? FileManager.default.contentsOfDirectory(atPath: picked)) ?? []).filter { !$0.hasPrefix(".") }
        if visible.isEmpty || !list(picked).isEmpty { return picked }
        return (picked as NSString).appendingPathComponent(defaultFolderName)
    }

    /// Comparable form of a folder path (macOS volumes are case-insensitive by default).
    static func norm(_ p: String) -> String {
        var s = URL(fileURLWithPath: expandTilde(p)).standardizedFileURL.resolvingSymlinksInPath().path
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s.lowercased()
    }
}

// ------------------------------------------------------------------ running Claude processes
struct ClaudeInstance {
    let pid: pid_t
    let userDataDir: String?      // nil: the normal Claude (no profile)
}

enum ClaudeProcs {
    static func allPids() -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) * 2)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return got > 0 ? Array(pids.prefix(Int(got))).filter { $0 > 0 } : []
    }

    static func execPath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * 1024)   // PROC_PIDPATHINFO_MAXSIZE: larger sizes are refused
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// Exact argv of a process (KERN_PROCARGS2): spaces in arguments are kept, unlike ps.
    static func args(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: Int(argmax))
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        size = Int(argmax)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        var argc: Int32 = 0
        memcpy(&argc, buf, 4)
        var i = 4
        while i < size && buf[i] != 0 { i += 1 }      // exec path
        while i < size && buf[i] == 0 { i += 1 }      // padding
        var out: [String] = []
        while out.count < Int(argc) && i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return out
    }

    static func userDataDir(_ a: [String]) -> String? {
        for (i, s) in a.enumerated() {
            if s.hasPrefix("--user-data-dir=") {
                return String(s.dropFirst("--user-data-dir=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
            if s == "--user-data-dir", i + 1 < a.count { return a[i + 1] }
        }
        return nil
    }

    /// Every Claude Desktop main process (helpers carry --type= and are skipped).
    static func instances() -> [ClaudeInstance] {
        allPids().compactMap { pid in
            guard let p = execPath(pid), p.hasSuffix("/Contents/MacOS/Claude"), p.contains("Claude.app/"),
                  let a = args(pid), !a.contains(where: { $0.hasPrefix("--type=") }) else { return nil }
            return ClaudeInstance(pid: pid, userDataDir: userDataDir(a))
        }
    }

    /// norm(user-data-dir) -> pid, for every running profile.
    static func runningDirs() -> [String: pid_t] {
        var m: [String: pid_t] = [:]
        for i in instances() { if let d = i.userDataDir { m[Profiles.norm(d)] = i.pid } }
        return m
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
}

// ------------------------------------------------------------------ Apple Events to one process
enum AppleEvents {
    // Four-char codes: 'GURL' (get URL), 'aevt'/'rapp' (reopen), '----' (direct object).
    static let GURL: UInt32 = 0x4755_524C, aevt: UInt32 = 0x6165_7674, rapp: UInt32 = 0x7261_7070, direct: UInt32 = 0x2D2D_2D2D

    @discardableResult
    static func send(pid: pid_t, eventClass: UInt32, eventID: UInt32, url: String? = nil) -> Bool {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let ev = NSAppleEventDescriptor(eventClass: eventClass, eventID: eventID, targetDescriptor: target,
                                        returnID: -1 /* kAutoGenerateReturnID */, transactionID: 0 /* kAnyTransactionID */)
        if let url = url { ev.setParam(NSAppleEventDescriptor(string: url), forKeyword: direct) }
        do {
            _ = try ev.sendEvent(options: NSAppleEventDescriptor.SendOptions.noReply, timeout: 10)
            return true
        } catch {
            AppInfo.log("Apple Event to pid \(pid) failed: \(error)")
            return false
        }
    }

    /// Hands a claude:// link to exactly this Claude process (its app.on("open-url") gets it).
    static func openURL(pid: pid_t, url: String) -> Bool { send(pid: pid, eventClass: GURL, eventID: GURL, url: url) }

    private static var permissionAsked = false

    /// Asks macOS once for "ClaudeMulti may control Claude" (needs a running Claude), so the prompt
    /// shows up when a profile starts and not in the middle of a sign-in. Runs off the main thread.
    static func requestPermission() {
        if permissionAsked { return }
        permissionAsked = true
        DispatchQueue.global(qos: .utility).async {
            var desc = NSAppleEventDescriptor(bundleIdentifier: AppInfo.claudeBundleID).aeDesc!.pointee
            let wild: UInt32 = 0x2A2A_2A2A   // typeWildCard '****'
            let st = AEDeterminePermissionToAutomateTarget(&desc, wild, wild, true)
            if st == -600 { DispatchQueue.main.async { permissionAsked = false } }   // Claude not running yet: ask later
            AppInfo.log("automation permission for Claude: \(st == 0 ? "granted" : "status \(st)")")
        }
    }

    static func bringToFront(pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.activate()
        send(pid: pid, eventClass: aevt, eventID: rapp)      // re-shows the window if it was closed
    }
}

// ------------------------------------------------------------------ launching
enum Launcher {
    static func claudeAppURL() throws -> URL {
        for p in ["/Applications/Claude.app", AppInfo.home + "/Applications/Claude.app"]
        where FileManager.default.isExecutableFile(atPath: p + "/Contents/MacOS/Claude") {
            return URL(fileURLWithPath: p)
        }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppInfo.claudeBundleID) { return u }
        throw AppError("Claude Desktop was not found on this Mac.\nInstall it from claude.ai/download first.")
    }

    private static var recentStarts: [String: Date] = [:]

    /// Opens Claude Desktop for a profile. If it already runs, brings it forward (and hands it the link).
    static func startDesktop(profileDir: String, loginURL: String?) throws {
        let app = try claudeAppURL()
        try Profiles.ensure(profileDir)
        let key = Profiles.norm(profileDir)

        if let pid = ClaudeProcs.runningDirs()[key] {
            if let u = loginURL, !AppleEvents.openURL(pid: pid, url: u) {
                throw AppError("Could not send the link to the running profile.\nAllow ClaudeMulti to control Claude in System Settings > Privacy & Security > Automation.")
            }
            AppleEvents.bringToFront(pid: pid)
            return
        }
        // A second start a moment later would run two Claudes on one folder.
        if loginURL == nil, let t = recentStarts[key], Date().timeIntervalSince(t) < 15 { return }
        recentStarts[key] = Date()

        var args = ["-n", "-a", app.path]
        if let u = loginURL { args.append(u) }       // a new instance receives it as its open-url event
        args += ["--args", "--user-data-dir=" + profileDir]
        try runTool("/usr/bin/open", args)
        AppInfo.log("started profile \(profileDir)\(loginURL == nil ? "" : " with a link")")
    }

    // ---- Claude Code

    static func findClaudeCode() -> String? {
        let h = AppInfo.home
        let candidates = [h + "/.local/bin/claude", h + "/.claude/local/claude", "/opt/homebrew/bin/claude",
                          "/usr/local/bin/claude", h + "/.npm-global/bin/claude", h + "/.bun/bin/claude", h + "/.volta/bin/claude"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        // Apps don't get the shell's PATH: ask a login shell.
        if let out = try? runTool("/bin/zsh", ["-lc", "command -v claude"], capture: true) {
            let p = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static let defaultConfig = "default"   // link value: use Claude Code's normal ~/.claude

    static func linkFile(_ profileDir: String) -> String { profileDir + "/claude-code-link.txt" }

    /// The profile's Claude Code config folder: a linked existing one, "default", or <profile>/claude-code.
    static func codeConfigDir(_ profileDir: String) -> String {
        if let v = try? String(contentsOfFile: linkFile(profileDir), encoding: .utf8) {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return profileDir + "/claude-code"
    }

    static func isLinked(_ profileDir: String) -> Bool { FileManager.default.fileExists(atPath: linkFile(profileDir)) }

    static func linkCodeConfig(_ profileDir: String, _ configDir: String) throws {
        try Profiles.ensure(profileDir)
        try configDir.write(toFile: linkFile(profileDir), atomically: true, encoding: .utf8)
    }

    /// Claude Code keeps each config folder's sign-in in its own Keychain item, named after the first
    /// 8 hex digits of SHA-256(CLAUDE_CONFIG_DIR) (checked on a real Mac, see spike/FINDINGS.md).
    static func keychainService(_ configDir: String) -> String {
        let hex = SHA256.hash(data: Data(configDir.utf8)).map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-" + hex.prefix(8)
    }

    /// The Keychain item of the profile's OWN Claude Code folder, if it exists. Never for linked
    /// (imported) folders or the default ~/.claude: those belong to setups outside ClaudeMulti.
    static func ownKeychainLogin(_ profileDir: String) -> String? {
        guard !isLinked(profileDir) else { return nil }
        let svc = keychainService(profileDir + "/claude-code")
        // Attributes only (no -g/-w): reads no secret and shows no prompt.
        return (try? runTool("/usr/bin/security", ["find-generic-password", "-s", svc])) != nil ? svc : nil
    }

    static func removeKeychainLogin(_ service: String) throws {
        guard service.hasPrefix("Claude Code-credentials-"), service.count == "Claude Code-credentials-".count + 8 else { return }
        try runTool("/usr/bin/security", ["delete-generic-password", "-s", service])
    }

    static func projectsDir(_ configDir: String) -> String {
        (configDir == defaultConfig ? AppInfo.home + "/.claude" : configDir) + "/projects"
    }

    static func lastCodeDir(_ profileDir: String) -> String {
        if let v = try? String(contentsOfFile: profileDir + "/code-last-dir.txt", encoding: .utf8) {
            let d = v.trimmingCharacters(in: .whitespacesAndNewlines)
            var isDir: ObjCBool = false
            if !d.isEmpty && FileManager.default.fileExists(atPath: d, isDirectory: &isDir) && isDir.boolValue { return d }
        }
        return AppInfo.home
    }

    /// Opens Terminal in workDir with this profile's Claude Code.
    static func startCode(profileDir: String, name: String, workDir: String?, claudeArgs: String? = nil) throws {
        guard let claude = findClaudeCode() else {
            throw AppError("Claude Code (the 'claude' command) is not installed.\n\nInstall it from https://claude.com/claude-code and try again.")
        }
        let wd = URL(fileURLWithPath: expandTilde(workDir ?? lastCodeDir(profileDir))).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: wd, isDirectory: &isDir), isDir.boolValue else { throw AppError("Folder not found: " + wd) }

        try Profiles.ensure(profileDir)
        let cfgDir = codeConfigDir(profileDir)
        let useDefault = cfgDir == defaultConfig
        if !useDefault { try FileManager.default.createDirectory(atPath: cfgDir, withIntermediateDirectories: true) }
        // Only the profile's own folder: imported setups and ~/.claude are left as they are.
        if !useDefault && !isLinked(profileDir) {
            GlobalInstructions.sync(configDir: cfgDir, on: Config.load().shareInstructions)
        }
        try wd.write(toFile: profileDir + "/code-last-dir.txt", atomically: true, encoding: .utf8)

        // A small start script keeps the environment inside the new terminal, so running
        // "claude" again in that window stays on this profile.
        let shown = useDefault ? "default ~/.claude" : cfgDir
        var s = "#!/bin/zsh\n# Written by ClaudeMulti: Claude Code for profile \(name)\n"
        // "default" means Claude Code's normal setup: the variable must be unset.
        s += useDefault ? "unset CLAUDE_CONFIG_DIR\n" : "export CLAUDE_CONFIG_DIR=\(shellQuote(cfgDir))\n"
        s += "cd \(shellQuote(wd)) || exit 1\n"
        s += "printf '\\033]0;%s\\007' \(shellQuote("Claude Code - " + name))\n"
        s += "echo \(shellQuote("Claude Code - profile \(name)   (config: \(shown))"))\n"
        s += shellQuote(claude) + (claudeArgs.map { " " + $0 } ?? "") + "\n"
        s += "exec /bin/zsh -il\n"
        let script = profileDir + "/claude-code-start.command"
        try s.write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        try runTool("/usr/bin/open", ["-a", "Terminal", script])
    }
}

// ------------------------------------------------------------------ global instructions in profiles
//
// With CLAUDE_CONFIG_DIR set, Claude Code no longer reads ~/.claude/CLAUDE.md or ~/.claude/rules.
// ClaudeMulti brings them back in the profile's own Claude Code folder, without copying or changing
// anything in ~/.claude:
//   - CLAUDE.md gets a small marked block that imports ~/.claude/CLAUDE.md (the user's own lines in
//     that file are kept);
//   - rules/ becomes a link to ~/.claude/rules, if the profile has no rules folder of its own.
// Turned off (Settings), the block and the link are removed again.
enum GlobalInstructions {
    static let begin = "<!-- ClaudeMulti: start. Imports your global ~/.claude/CLAUDE.md into this profile (off: ClaudeMulti › Settings) -->"
    static let end = "<!-- ClaudeMulti: end -->"
    static var globalDir: String { AppInfo.home + "/.claude" }

    static func sync(configDir: String, on: Bool) {
        let fm = FileManager.default
        guard Profiles.norm(configDir) != Profiles.norm(globalDir) else { return }

        // CLAUDE.md: our block at the top, the rest untouched. Never write through a link.
        let md = configDir + "/CLAUDE.md"
        let isLink = (try? fm.destinationOfSymbolicLink(atPath: md)) != nil
        if !isLink {
            let old = (try? String(contentsOfFile: md, encoding: .utf8)) ?? ""
            var rest = old
            if let a = rest.range(of: begin), let b = rest.range(of: end, range: a.upperBound..<rest.endIndex) {
                var upper = b.upperBound
                if upper < rest.endIndex && rest[upper] == "\n" { upper = rest.index(after: upper) }
                rest.removeSubrange(a.lowerBound..<upper)
            }
            var new = rest
            if on && fm.fileExists(atPath: globalDir + "/CLAUDE.md") {
                new = begin + "\n@~/.claude/CLAUDE.md\n" + end + "\n" + rest
            }
            if new != old {
                if new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? fm.removeItem(atPath: md)
                } else {
                    do { try new.write(toFile: md, atomically: true, encoding: .utf8) } catch { AppInfo.log("could not update \(md): \(error)") }
                }
            }
        }

        // rules/: a link to ~/.claude/rules (keeps the rules' own "paths:" scoping, unlike imports).
        let rules = configDir + "/rules", target = globalDir + "/rules"
        let ours = (try? fm.destinationOfSymbolicLink(atPath: rules)) == target
        var isDir: ObjCBool = false
        let globalRules = fm.fileExists(atPath: target, isDirectory: &isDir) && isDir.boolValue
        if on && globalRules {
            if !ours && (try? fm.attributesOfItem(atPath: rules)) == nil {
                try? fm.createSymbolicLink(atPath: rules, withDestinationPath: target)
            }
        } else if ours {
            try? fm.removeItem(atPath: rules)       // removes the link only
        }
    }
}

// ------------------------------------------------------------------ profile colours and icons
//
// Every profile runs the same Claude.app, so the Claude windows themselves all have Claude's icon
// (changing it would mean modifying Claude). Each profile gets a colour instead, used for its
// shortcut icons (which can be kept in the Dock), the menu-bar label and the list.
enum ProfileStyle {
    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.20, green: 0.47, blue: 0.96, alpha: 1),   // blue
        NSColor(srgbRed: 0.20, green: 0.66, blue: 0.33, alpha: 1),   // green
        NSColor(srgbRed: 0.56, green: 0.27, blue: 0.68, alpha: 1),   // purple
        NSColor(srgbRed: 0.90, green: 0.57, blue: 0.00, alpha: 1),   // amber
        NSColor(srgbRed: 0.00, green: 0.59, blue: 0.53, alpha: 1),   // teal
        NSColor(srgbRed: 0.84, green: 0.20, blue: 0.52, alpha: 1),   // pink
        NSColor(srgbRed: 0.25, green: 0.32, blue: 0.71, alpha: 1),   // indigo
        NSColor(srgbRed: 0.83, green: 0.18, blue: 0.18, alpha: 1),   // red
    ]
    static let names = ["Blue", "Green", "Purple", "Amber", "Teal", "Pink", "Indigo", "Red"]

    /// The normal Claude (no profile): Claude's own clay colour.
    static let mainColor = NSColor(srgbRed: 0.80, green: 0.38, blue: 0.25, alpha: 1)

    static func colorFile(_ profileDir: String) -> String { profileDir + "/profile-color.txt" }

    static func savedIndex(_ profileDir: String) -> Int? {
        guard let s = try? String(contentsOfFile: colorFile(profileDir), encoding: .utf8),
              let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)), palette.indices.contains(i) else { return nil }
        return i
    }

    static func nameIndex(_ profileDir: String) -> Int {
        var h: UInt32 = 5381
        for b in (profileDir as NSString).lastPathComponent.lowercased().utf8 { h = (h &* 33) &+ UInt32(b) }
        return Int(h % UInt32(palette.count))
    }

    static func colorIndex(_ profileDir: String) -> Int { savedIndex(profileDir) ?? nameIndex(profileDir) }

    /// Gives every profile without a colour one that no other profile uses yet (while colours last), and saves it.
    static func assignMissing(root: String) {
        let dirs = Profiles.list(root).map { Profiles.dir(root, $0) }
        var used = Set(dirs.compactMap { savedIndex($0) })
        for d in dirs where savedIndex(d) == nil {
            var i = nameIndex(d)
            if used.count < palette.count { while used.contains(i) { i = (i + 1) % palette.count } }
            try? setColorIndex(d, i)
            used.insert(i)
        }
    }

    static func color(_ profileDir: String) -> NSColor { palette[colorIndex(profileDir)] }

    static func setColorIndex(_ profileDir: String, _ i: Int) throws {
        try String((i % palette.count + palette.count) % palette.count).write(toFile: colorFile(profileDir), atomically: true, encoding: .utf8)
    }

    /// Rounded square in the profile colour, Claude's asterisk (or ">_" for Claude Code) and the name.
    static func icon(name: String, color: NSColor, code: Bool = false, size: CGFloat = 512) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let box = r.insetBy(dx: size * 0.08, dy: size * 0.08)
            let path = NSBezierPath(roundedRect: box, xRadius: size * 0.19, yRadius: size * 0.19)
            let top = color.blended(withFraction: 0.18, of: .white) ?? color
            let bottom = color.blended(withFraction: 0.22, of: .black) ?? color
            NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -90)

            func drawCentered(_ s: String, font: NSFont, centerY: CGFloat, alpha: CGFloat = 1) {
                let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
                let sz = a.size()
                a.draw(at: NSPoint(x: r.midX - sz.width / 2, y: centerY - sz.height / 2))
            }
            let glyph = code ? ">_" : "\u{2733}\u{FE0E}"
            drawCentered(glyph, font: NSFont.systemFont(ofSize: size * (code ? 0.17 : 0.27), weight: .heavy),
                         centerY: box.minY + box.height * 0.68, alpha: 0.95)
            // The name, shrunk to fit the width.
            var fs = size * 0.19
            let maxW = box.width * 0.84
            var font = NSFont.systemFont(ofSize: fs, weight: .bold)
            while fs > size * 0.08 && NSAttributedString(string: name, attributes: [.font: font]).size().width > maxW {
                fs -= size * 0.01
                font = NSFont.systemFont(ofSize: fs, weight: .bold)
            }
            func width(_ s: String) -> CGFloat { NSAttributedString(string: s, attributes: [.font: font]).size().width }
            var label = name
            if width(label) > maxW {                      // still too long at the smallest size: cut with …
                while label.count > 1 && width(label + "…") > maxW { label.removeLast() }
                label += "…"
            }
            drawCentered(label, font: font, centerY: box.minY + box.height * 0.28)
            return true
        }
    }

    /// Writes an .icns file (all standard sizes) with ImageIO; no external tools.
    static func writeICNS(_ img: NSImage, to path: String) -> Bool {
        let sizes = [16, 32, 64, 128, 256, 512, 1024]
        guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "com.apple.icns" as CFString, sizes.count, nil) else { return false }
        for px in sizes {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
            rep.size = NSSize(width: px, height: px)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            img.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            guard let cg = rep.cgImage else { return false }
            CGImageDestinationAddImage(dest, cg, nil)
        }
        return CGImageDestinationFinalize(dest)
    }

    /// A small filled circle, for menus and labels.
    static func dot(_ color: NSColor, size: CGFloat = 10) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }
}

// ------------------------------------------------------------------ desktop shortcuts
enum Shortcuts {
    static var desktop: String { AppInfo.home + "/Desktop" }

    static func path(_ name: String, code: Bool) -> String { desktop + "/" + (code ? "Claude Code - " : "Claude - ") + name + ".app" }

    /// A tiny AppleScript app on the Desktop that runs "ClaudeMulti --profile <name> [--code]",
    /// with the profile's own coloured icon (it can be dragged into the Dock). It finds ClaudeMulti
    /// by bundle id, so it keeps working when the app is moved or updated.
    static func forProfile(_ name: String, profileDir: String, code: Bool) throws -> String {
        let p = path(name, code: code)
        let cmd = "/usr/bin/open -n -g -b " + shellQuote(AppInfo.bundleID) + " --args --profile " + shellQuote(name) + (code ? " --code" : "")
        let script = "do shell script \"" + cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        if FileManager.default.fileExists(atPath: p) { try FileManager.default.removeItem(atPath: p) }
        try runTool("/usr/bin/osacompile", ["-o", p, "-e", script])
        setIcon(p, name: name, profileDir: profileDir, code: code)
        return p
    }

    /// Puts the profile's icon inside the applet (its own applet.icns) and signs it again, so the
    /// shortcut stays a valid, signed app (an icon pasted on top would break its signature).
    static func setIcon(_ appPath: String, name: String, profileDir: String, code: Bool) {
        let img = ProfileStyle.icon(name: name, color: ProfileStyle.color(profileDir), code: code, size: 1024)
        let plist = appPath + "/Contents/Info.plist"
        // osacompile's asset catalog would win over applet.icns: use only our icon.
        _ = try? runTool("/usr/bin/plutil", ["-remove", "CFBundleIconName", plist])
        try? FileManager.default.removeItem(atPath: appPath + "/Contents/Resources/Assets.car")
        // A background helper: no Dock tile of its own when clicked, just the profile coming forward.
        _ = try? runTool("/usr/bin/plutil", ["-replace", "LSUIElement", "-bool", "YES", plist])
        let slug = name.replacingOccurrences(of: #"[^A-Za-z0-9]"#, with: "-", options: .regularExpression)
        _ = try? runTool("/usr/bin/plutil", ["-replace", "CFBundleIdentifier", "-string", AppInfo.bundleID + ".shortcut." + slug + (code ? ".code" : ""), plist])
        if ProfileStyle.writeICNS(img, to: appPath + "/Contents/Resources/applet.icns") {
            _ = try? runTool("/usr/bin/codesign", ["--force", "--sign", "-", appPath])
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: appPath)   // Finder/Dock refresh
        }
    }

    /// After a colour change: repaint the profile's existing shortcuts.
    static func refreshIcons(_ name: String, profileDir: String) {
        for code in [false, true] where FileManager.default.fileExists(atPath: path(name, code: code) + "/Contents/Resources/Scripts/main.scpt") {
            setIcon(path(name, code: code), name: name, profileDir: profileDir, code: code)
        }
    }

    static func removeForProfile(_ name: String) {
        for code in [false, true] {
            let p = path(name, code: code)
            // Only remove what ClaudeMulti made (an AppleScript applet).
            if FileManager.default.fileExists(atPath: p + "/Contents/Resources/Scripts/main.scpt") { try? FileManager.default.removeItem(atPath: p) }
        }
    }
}

// ------------------------------------------------------------------ import existing Claude Code setups
struct FoundConfig: Identifiable {
    let id = UUID()
    var name: String
    let dir: String
    let source: String
    let sessions: Int
    let last: Date?
}

struct ProjectInfo: Identifiable {
    var id: String { cwd }
    let cwd: String
    var sessions: Int
    var last: Date
}

enum Importer {
    static var home: String { AppInfo.home }

    static func pretty(_ dir: String) -> String {
        if dir == Launcher.defaultConfig { return "~/.claude (default)" }
        return dir.hasPrefix(home) ? "~" + dir.dropFirst(home.count) : dir
    }

    static func sanitize(_ s: String) -> String? {
        let t = s.replacingOccurrences(of: #"[^A-Za-z0-9 _\-]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
        return Profiles.isValidName(t) ? t : nil
    }

    static func stripClaude(_ s: String) -> String {
        s.replacingOccurrences(of: #"^claude[-_ ]?"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    static func nameFromFile(_ f: String) -> String? { sanitize(stripClaude(((f as NSString).lastPathComponent as NSString).deletingPathExtension)) }

    static func nameFromDir(_ d: String) -> String {
        if d == Launcher.defaultConfig { return "main" }
        var n = (d as NSString).lastPathComponent
        while n.hasPrefix(".") { n.removeFirst() }
        return sanitize(stripClaude(n)) ?? "main"
    }

    static func expand(_ v: String) -> String {
        var s = v.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        for h in ["${HOME}", "$HOME", "~"] where s == h || s.hasPrefix(h + "/") { s = home + s.dropFirst(h.count); break }
        return URL(fileURLWithPath: s).standardizedFileURL.path
    }

    static func firstMatch(_ pattern: String, _ text: String, group: Int = 1) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
              let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: group), in: text) else { return nil }
        return String(text[r])
    }

    static let scriptPattern = #"^\s*(?:export\s+)?CLAUDE_CONFIG_DIR=("[^"\n]+"|'[^'\n]+'|[^\s;]+)"#
    static let aliasPattern = #"^\s*alias\s+([A-Za-z0-9_.\-]+)=['"][^'"\n]*?CLAUDE_CONFIG_DIR=([^\s'";]+)"#

    /// Finds Claude Code configs: launcher scripts in scanFolder (top level), aliases in the shell
    /// startup files, ~/.claude-* folders, and the default ~/.claude.
    static func detect(scanFolder: String) -> [FoundConfig] {
        var found: [FoundConfig] = []
        var seen = Set<String>()
        let fm = FileManager.default
        func add(_ name: String?, _ dir: String, _ source: String) {
            guard let name = name, !seen.contains(dir) else { return }
            var isDir: ObjCBool = false
            if dir != Launcher.defaultConfig && !(fm.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue) { return }
            seen.insert(dir)
            let st = stats(Launcher.projectsDir(dir))
            found.append(FoundConfig(name: name, dir: dir, source: source, sessions: st.0, last: st.1))
        }

        if !scanFolder.isEmpty, let files = try? fm.contentsOfDirectory(atPath: scanFolder) {
            for f in files.sorted() where ["sh", "command", "zsh", "bash"].contains((f as NSString).pathExtension.lowercased()) {
                let path = scanFolder + "/" + f
                guard let attrs = try? fm.attributesOfItem(atPath: path), (attrs[.size] as? Int ?? 0) <= 65536,
                      let text = try? String(contentsOfFile: path, encoding: .utf8),
                      let v = firstMatch(scriptPattern, text) else { continue }
                let dir = expand(v)
                add(nameFromFile(f) ?? nameFromDir(dir), dir, f)
            }
        }

        for rc in [".zshrc", ".zprofile", ".bashrc", ".bash_profile", ".aliases"] {
            guard let text = try? String(contentsOfFile: home + "/" + rc, encoding: .utf8),
                  let rx = try? NSRegularExpression(pattern: aliasPattern, options: [.anchorsMatchLines]) else { continue }
            for m in rx.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let a = Range(m.range(at: 1), in: text), let d = Range(m.range(at: 2), in: text) else { continue }
                let dir = expand(String(text[d]))
                add(sanitize(stripClaude(String(text[a]))) ?? nameFromDir(dir), dir, "alias in ~/" + rc)
            }
        }

        if let items = try? fm.contentsOfDirectory(atPath: home) {
            for n in items.sorted() where n.hasPrefix(".claude-") {
                let d = home + "/" + n
                if fm.fileExists(atPath: d + "/.claude.json") || fm.fileExists(atPath: d + "/projects") { add(nameFromDir(d), d, "home folder") }
            }
        }
        if fm.fileExists(atPath: home + "/.claude") { add("main", Launcher.defaultConfig, "normal Claude Code") }
        return found
    }

    static func stats(_ projectsDir: String) -> (Int, Date?) {
        var n = 0
        var last: Date?
        let fm = FileManager.default
        for p in (try? fm.contentsOfDirectory(atPath: projectsDir)) ?? [] {
            for f in (try? fm.contentsOfDirectory(atPath: projectsDir + "/" + p)) ?? [] where f.hasSuffix(".jsonl") {
                n += 1
                if let t = (try? fm.attributesOfItem(atPath: projectsDir + "/" + p + "/" + f))?[.modificationDate] as? Date, last == nil || t > last! { last = t }
            }
        }
        return (n, last)
    }

    static func readCwd(_ jsonl: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: jsonl) else { return nil }
        defer { try? h.close() }
        let data = h.readData(ofLength: 2 * 1024 * 1024)
        var count = 0
        for line in data.split(separator: UInt8(ascii: "\n")) {
            count += 1
            if count > 60 { break }
            if let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let c = o["cwd"] as? String, !c.isEmpty { return c }
        }
        return nil
    }

    /// Past Claude Code projects of a config, newest first.
    static func projects(_ configDir: String) -> [ProjectInfo] {
        let pd = Launcher.projectsDir(configDir)
        let fm = FileManager.default
        var byCwd: [String: ProjectInfo] = [:]
        for p in (try? fm.contentsOfDirectory(atPath: pd)) ?? [] {
            let dir = pd + "/" + p
            let files: [(String, Date)] = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".jsonl") }.map {
                (dir + "/" + $0, ((try? fm.attributesOfItem(atPath: dir + "/" + $0))?[.modificationDate] as? Date) ?? .distantPast)
            }.sorted { $0.1 > $1.1 }
            guard !files.isEmpty else { continue }
            var cwd: String?
            for f in files.prefix(5) { cwd = readCwd(f.0); if cwd != nil { break } }
            guard let c = cwd else { continue }
            var pi = byCwd[c] ?? ProjectInfo(cwd: c, sessions: 0, last: .distantPast)
            pi.sessions += files.count
            if files[0].1 > pi.last { pi.last = files[0].1 }
            byCwd[c] = pi
        }
        return byCwd.values.sorted { $0.last > $1.last }
    }
}
