// ClaudeMulti for macOS - Google sign-in link routing.
//
// Google sign-in in Claude can go through the web browser, which returns with a claude://
// link. macOS hands that link to Claude.app, so it lands in the normal Claude, which ignores
// it because it did not start that sign-in, and the profile that did start it waits forever.
//
// Claude writes "[Auth] Using system browser for: ..." to its log (~/Library/Logs/Claude/main.log,
// shared by every Claude instance on macOS) when it sends a sign-in to the browser. The Claude
// window used last is the one where the user clicked "Continue with Google". If that is a
// profile, ClaudeMulti becomes the claude:// handler for the length of that sign-in, receives
// the link, sends it with an Apple Event to that profile's process only, and gives claude://
// back to Claude. Claude checks a one-time code in the link, so only the profile that started
// the sign-in can use it. All other claude:// links are passed on to the normal Claude.

import AppKit

final class LinkRouter {
    static let shared = LinkRouter()
    static let window: TimeInterval = 30 * 60          // Claude keeps the sign-in code 30 minutes

    private(set) var enabled = false
    private(set) var claimed = false                   // ClaudeMulti is the claude:// handler right now
    private var lastClaudePid: pid_t?
    private var pending: (pid: pid_t, since: Date)?
    private var timer: Timer?
    private var logOffset: UInt64 = 0
    private var started = false

    private var logPath: String {
        #if CLAUDEMULTI_DEV
        if let p = ProcessInfo.processInfo.environment["CLAUDEMULTI_CLAUDE_LOG"] { return p }   // tests only
        #endif
        return AppInfo.home + "/Library/Logs/Claude/main.log"
    }

    func start(enabled on: Bool) {
        if !started {
            started = true
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                              object: nil, queue: .main) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == AppInfo.claudeBundleID else { return }
                self?.lastClaudePid = app.processIdentifier
            }
            if let f = NSWorkspace.shared.frontmostApplication, f.bundleIdentifier == AppInfo.claudeBundleID {
                lastClaudePid = f.processIdentifier
            }
            logOffset = fileSize(logPath)              // only what Claude writes from now on
            if isOurs() { claimed = true; giveBack(nil) } // left over from a crash
        }
        setEnabled(on)
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        timer?.invalidate()
        timer = nil
        if on {
            logOffset = fileSize(logPath)
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        } else {
            pending = nil
            giveBack(nil)
        }
    }

    private func tick() {
        for line in readNewLogLines() where line.contains("[Auth] Using system browser for") { browserSignInStarted() }
        if let p = pending {
            if Date().timeIntervalSince(p.since) > Self.window || !ClaudeProcs.isAlive(p.pid) {
                AppInfo.log("sign-in wait for pid \(p.pid) ended without a link")
                pending = nil
                giveBack(nil)
            } else if !isOurs() {
                claim()                                // a Claude that just started took claude:// back
            }
        }
    }

    private func browserSignInStarted() {
        let inst = ClaudeProcs.instances()
        var who = lastClaudePid.flatMap { p in inst.first { $0.pid == p } }
        if who == nil {
            // Nothing known about focus: only safe if a single profile runs and no normal Claude.
            let profiles = inst.filter { $0.userDataDir != nil }
            if profiles.count == 1 && !inst.contains(where: { $0.userDataDir == nil }) { who = profiles[0] }
        }
        guard let w = who, let dir = w.userDataDir else { return }   // the normal Claude: macOS routes it already
        pending = (w.pid, Date())
        AppInfo.log("profile \(dir) (pid \(w.pid)) is waiting for a browser sign-in")
        claim()
    }

    /// A claude:// link from macOS (ClaudeMulti is the handler while a profile signs in).
    func handle(url: String) {
        let isLogin = url.lowercased().hasPrefix("claude://login/") || url.lowercased().hasPrefix("claude://sso-callback")
        AppInfo.log("received a claude:// link (\(isLogin ? "sign-in" : "other"))")
        if isLogin, let p = pending, ClaudeProcs.isAlive(p.pid) {
            pending = nil
            giveBack(nil)
            if AppleEvents.openURL(pid: p.pid, url: url) {
                NSRunningApplication(processIdentifier: p.pid)?.activate()
                AppInfo.log("sign-in link sent to pid \(p.pid)")
            } else {
                // Most likely the Automation permission was refused. Never give the link to another Claude.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url, forType: .string)
                NSApp.activate(ignoringOtherApps: true)
                UI.error("ClaudeMulti could not hand the sign-in link to the profile.\n\nAllow ClaudeMulti in System Settings › Privacy & Security › Automation (Claude), then select the profile and use 'Paste login link…'. The link is already on the clipboard.")
            }
            return
        }
        forwardToNormalClaude(url)
        if pending == nil { giveBack(nil) }
    }

    private func forwardToNormalClaude(_ url: String) {
        guard let app = try? Launcher.claudeAppURL() else { return }
        if let main = ClaudeProcs.instances().first(where: { $0.userDataDir == nil }) {
            if AppleEvents.openURL(pid: main.pid, url: url) {
                NSRunningApplication(processIdentifier: main.pid)?.activate()
            } else {
                _ = try? runTool("/usr/bin/open", ["-a", app.path, url])   // let macOS pick a Claude window
            }
            return
        }
        // The normal Claude is not running: start it with the link (no arguments = the normal Claude).
        _ = try? runTool("/usr/bin/open", ["-n", "-a", app.path, url])
    }

    // ---- claude:// handler

    func isOurs() -> Bool {
        guard let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://x")!) else { return false }
        return u.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
    }

    private func claim() {
        claimed = true
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "claude") { err in
            if let err = err { AppInfo.log("could not take claude:// links: \(err)") }
        }
    }

    /// Makes Claude the claude:// handler again.
    func giveBack(_ done: (() -> Void)?) {
        guard claimed, let app = try? Launcher.claudeAppURL() else { done?(); return }
        claimed = false
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "claude") { err in
            if let err = err { AppInfo.log("could not give claude:// links back to Claude: \(err)") }
            DispatchQueue.main.async { done?() }
        }
    }

    // ---- Claude's log

    private func fileSize(_ p: String) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private func readNewLogLines() -> [String] {
        let size = fileSize(logPath)
        if size < logOffset { logOffset = 0 }           // the log was rotated
        guard size > logOffset, let h = FileHandle(forReadingAtPath: logPath) else { return [] }
        defer { try? h.close() }
        do { try h.seek(toOffset: logOffset) } catch { return [] }
        let data = h.readData(ofLength: Int(min(size - logOffset, 4 * 1024 * 1024)))
        guard let nl = data.lastIndex(of: 0x0A) else { return [] }    // complete lines only
        logOffset += UInt64(nl - data.startIndex + 1)
        return String(decoding: data[data.startIndex..<nl], as: UTF8.self).components(separatedBy: "\n")
    }
}
