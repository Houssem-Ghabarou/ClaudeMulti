// Tests for the macOS core logic (Sources/Core.swift). Run with:  ./macos/test.sh
// They use a throw-away home folder (CLAUDEMULTI_HOME), never the real ~/.claude or Claude data.

import Foundation

var failures = 0
func check(_ cond: Bool, _ what: String, file: String = #file, line: Int = #line) {
    if cond { print("  ok    \(what)") } else { failures += 1; print("  FAIL  \(what)  (line \(line))") }
}

@main
enum Tests {
    static func main() {
        let home = AppInfo.home
        guard home.contains("claudemulti-test") else { print("CLAUDEMULTI_HOME must point at a test folder"); exit(2) }
        let fm = FileManager.default

        print("profile names")
        check(Profiles.isValidName("Team"), "Team is valid")
        check(Profiles.isValidName("Client A_1-x"), "spaces, _ and - are valid")
        check(!Profiles.isValidName(" lead"), "leading space is invalid")
        check(!Profiles.isValidName("a/b"), "slash is invalid")
        check(!Profiles.isValidName(""), "empty is invalid")

        print("user-data-dir from argv (spaces kept)")
        check(ClaudeProcs.userDataDir(["/x/Claude", "--user-data-dir=/Users/a/Claude Profiles/Client A"]) == "/Users/a/Claude Profiles/Client A", "--user-data-dir=<path with spaces>")
        check(ClaudeProcs.userDataDir(["/x/Claude", "--user-data-dir", "/p/q"]) == "/p/q", "--user-data-dir <path>")
        check(ClaudeProcs.userDataDir(["/x/Claude"]) == nil, "no flag: normal Claude")
        try? fm.createDirectory(atPath: home + "/Real Dir", withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: home + "/link", withDestinationPath: home + "/Real Dir")
        check(Profiles.norm(home + "/Real Dir/") == Profiles.norm(home + "/real dir"), "norm: trailing slash and case")
        check(Profiles.norm(home + "/link") == Profiles.norm(home + "/Real Dir"), "norm: symlink resolved")

        print("this process's own argv via sysctl")
        let me = ClaudeProcs.args(getpid()) ?? []
        check(me.last == "--probe arg with spaces", "last argument read back exactly: \(me.last ?? "nil")")

        print("config")
        let c = Config(); c.root = home + "/Profiles"; c.scanFolder = home + "/scripts"; c.routeLinks = false; c.save()
        let c2 = Config.load()
        check(c2.root == c.root && c2.scanFolder == c.scanFolder && c2.routeLinks == false, "save + load round trip")

        print("profiles list")
        for n in ["Team", "perso", "Client A", ".hidden", "-dash", "x"] { try? Profiles.ensure(c.root + "/" + n) }
        fm.createFile(atPath: c.root + "/file.txt", contents: Data())
        check(Profiles.list(c.root) == ["Client A", "perso", "Team", "x"], "lists folders with valid names only: \(Profiles.list(c.root))")
        check(fm.fileExists(atPath: c.root + "/Team/" + Profiles.marker), "a new profile gets the marker file")

        print("only real profiles are listed")
        for n in ["my-project", "notes", "Empty"] { try? fm.createDirectory(atPath: c.root + "/" + n, withIntermediateDirectories: true) }
        fm.createFile(atPath: c.root + "/my-project/README.md", contents: Data("hi".utf8))
        fm.createFile(atPath: c.root + "/notes/todo.md", contents: Data("hi".utf8))
        check(!Profiles.list(c.root).contains("my-project") && !Profiles.list(c.root).contains("notes"), "other folders are not profiles: \(Profiles.list(c.root))")
        check(!Profiles.list(c.root).contains("Empty"), "an empty folder is not a profile until used")
        for (n, f) in [("OldDesktop", "Local State"), ("OldCode", "claude-code-link.txt")] {
            try? fm.createDirectory(atPath: c.root + "/" + n, withIntermediateDirectories: true)
            fm.createFile(atPath: c.root + "/" + n + "/" + f, contents: Data())
        }
        try? fm.createDirectory(atPath: c.root + "/OldOwn/claude-code", withIntermediateDirectories: true)
        check(["OldDesktop", "OldCode", "OldOwn"].allSatisfy { Profiles.list(c.root).contains($0) }, "profiles made before the marker are still listed")
        var refused = false
        do { try Profiles.ensure(c.root + "/notes") } catch { refused = true }
        check(refused && !fm.fileExists(atPath: c.root + "/notes/" + Profiles.marker), "a folder with other files is never turned into a profile")
        check((try? Profiles.ensure(c.root + "/Empty")) != nil && Profiles.isProfile(c.root + "/Empty"), "an empty folder can become a profile")
        var launchRefused = false
        do { try Launcher.linkCodeConfig(c.root + "/my-project", home + "/.claude-x") } catch { launchRefused = true }
        check(launchRefused && !fm.fileExists(atPath: c.root + "/my-project/claude-code-link.txt"), "import does not write into a non-profile folder")

        print("choosing the profiles folder")
        let pick = home + "/Picked"
        try? fm.createDirectory(atPath: pick, withIntermediateDirectories: true)
        fm.createFile(atPath: pick + "/.DS_Store", contents: Data())
        check(Profiles.rootFor(picked: pick) == pick, "empty folder (hidden files ignored) is used as it is")
        try? fm.createDirectory(atPath: pick + "/repo", withIntermediateDirectories: true)
        check(Profiles.rootFor(picked: pick) == pick + "/ClaudeProfiles", "folder with other things gets a ClaudeProfiles folder inside")
        check(Profiles.rootFor(picked: c.root) == c.root, "folder that already holds profiles is used as it is")

        print("profile colours")
        ProfileStyle.assignMissing(root: c.root)
        check(!fm.fileExists(atPath: c.root + "/notes/profile-color.txt") && !fm.fileExists(atPath: c.root + "/my-project/profile-color.txt"), "colours are never written into other folders")
        let colors = Profiles.list(c.root).map { ProfileStyle.colorIndex(Profiles.dir(c.root, $0)) }
        check(Set(colors).count == colors.count, "every profile gets its own colour: \(colors)")
        try? ProfileStyle.setColorIndex(c.root + "/Team", 7)
        check(ProfileStyle.colorIndex(c.root + "/Team") == 7, "chosen colour is kept")
        try? ProfileStyle.setColorIndex(c.root + "/Team", 8)
        check(ProfileStyle.colorIndex(c.root + "/Team") == 0, "next colour wraps around")

        print("Claude Code config link")
        let team = c.root + "/Team"
        check(Launcher.codeConfigDir(team) == team + "/claude-code", "own folder by default")
        try? Launcher.linkCodeConfig(team, home + "/.claude-work")
        check(Launcher.codeConfigDir(team) == home + "/.claude-work" && Launcher.isLinked(team), "linked folder")
        check(Launcher.projectsDir(Launcher.defaultConfig) == home + "/.claude/projects", "default config uses ~/.claude")

        print("import detection")
        // ~/.claude-work with one chat in one project
        let proj = home + "/.claude-work/projects/-Users-x-proj"
        try? fm.createDirectory(atPath: proj, withIntermediateDirectories: true)
        let cwd = home + "/code/my proj"
        try? fm.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        let line1 = #"{"type":"summary"}"#
        let line2 = "{\"type\":\"user\",\"cwd\":\"" + cwd + "\"}"
        try? (line1 + "\n" + line2 + "\n").write(toFile: proj + "/s1.jsonl", atomically: true, encoding: .utf8)
        // ~/.claude-empty without data is ignored
        try? fm.createDirectory(atPath: home + "/.claude-empty", withIntermediateDirectories: true)
        // an alias in ~/.zshrc and a launcher script
        try? fm.createDirectory(atPath: home + "/.claude-perso", withIntermediateDirectories: true)
        fm.createFile(atPath: home + "/.claude-perso/.claude.json", contents: Data("{}".utf8))
        try? "alias claude-perso='CLAUDE_CONFIG_DIR=~/.claude-perso claude'\n".write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
        try? fm.createDirectory(atPath: c.scanFolder, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: home + "/cfg/client", withIntermediateDirectories: true)
        try? "#!/bin/zsh\nexport CLAUDE_CONFIG_DIR=\"$HOME/cfg/client\"\nclaude\n".write(toFile: c.scanFolder + "/claude-client.command", atomically: true, encoding: .utf8)

        let found = Importer.detect(scanFolder: c.scanFolder)
        let byDir = Dictionary(found.map { ($0.dir, $0) }, uniquingKeysWith: { a, _ in a })
        check(byDir[home + "/cfg/client"]?.name == "client", "launcher script -> 'client'")
        check(byDir[home + "/.claude-perso"]?.name == "perso" && byDir[home + "/.claude-perso"]?.source == "alias in ~/.zshrc", "zsh alias -> 'perso'")
        check(byDir[home + "/.claude-work"]?.name == "work" && byDir[home + "/.claude-work"]?.sessions == 1, "~/.claude-work with 1 chat")
        check(byDir[home + "/.claude-empty"] == nil, "empty ~/.claude-* folder ignored")
        check(byDir[Launcher.defaultConfig] == nil, "no ~/.claude: no 'main' row")

        print("resume: past projects")
        let ps = Importer.projects(home + "/.claude-work")
        check(ps.count == 1 && ps.first?.cwd == cwd && ps.first?.sessions == 1, "cwd read from the chat file: \(ps.first?.cwd ?? "nil")")

        print("global instructions in a profile's Claude Code")
        do {
            let g = home + "/.claude", cc = home + "/gi/Work/claude-code", md = cc + "/CLAUDE.md"
            try? fm.createDirectory(atPath: cc, withIntermediateDirectories: true)
            GlobalInstructions.sync(configDir: cc, on: true)
            check(!fm.fileExists(atPath: md), "no ~/.claude/CLAUDE.md: nothing written")
            try? fm.createDirectory(atPath: g + "/rules", withIntermediateDirectories: true)
            try? "global".write(toFile: g + "/CLAUDE.md", atomically: true, encoding: .utf8)
            try? "my own line\n".write(toFile: md, atomically: true, encoding: .utf8)
            GlobalInstructions.sync(configDir: cc, on: true)
            GlobalInstructions.sync(configDir: cc, on: true)
            let t = (try? String(contentsOfFile: md, encoding: .utf8)) ?? ""
            check(t.components(separatedBy: "@~/.claude/CLAUDE.md").count == 2, "import added once (twice synced)")
            check(t.hasSuffix("my own line\n") && t.hasPrefix(GlobalInstructions.begin), "block on top, own lines kept")
            check((try? fm.destinationOfSymbolicLink(atPath: cc + "/rules")) == g + "/rules", "rules linked to ~/.claude/rules")
            check(((try? String(contentsOfFile: g + "/CLAUDE.md", encoding: .utf8)) ?? "") == "global", "~/.claude/CLAUDE.md unchanged")
            GlobalInstructions.sync(configDir: cc, on: false)
            check(((try? String(contentsOfFile: md, encoding: .utf8)) ?? "") == "my own line\n", "off: block removed, own lines kept")
            check((try? fm.destinationOfSymbolicLink(atPath: cc + "/rules")) == nil && fm.fileExists(atPath: g + "/rules"), "off: link removed, ~/.claude/rules kept")
            try? fm.removeItem(atPath: md)
            GlobalInstructions.sync(configDir: cc, on: true)
            GlobalInstructions.sync(configDir: cc, on: false)
            check(!fm.fileExists(atPath: md), "off: a file holding only the block is removed")
            try? fm.createDirectory(atPath: cc + "/rules", withIntermediateDirectories: true)
            GlobalInstructions.sync(configDir: cc, on: true)
            check((try? fm.destinationOfSymbolicLink(atPath: cc + "/rules")) == nil, "profile's own rules folder is kept")
            try? fm.removeItem(atPath: md)
            try? fm.createSymbolicLink(atPath: md, withDestinationPath: g + "/CLAUDE.md")
            GlobalInstructions.sync(configDir: cc, on: true)
            check(((try? String(contentsOfFile: g + "/CLAUDE.md", encoding: .utf8)) ?? "") == "global", "never writes through a linked CLAUDE.md")
            GlobalInstructions.sync(configDir: g, on: true)
            check(((try? String(contentsOfFile: g + "/CLAUDE.md", encoding: .utf8)) ?? "") == "global", "~/.claude itself is never touched")
            try? fm.removeItem(atPath: g)
        }

        print("Claude Code Keychain name")
        check(Launcher.keychainService("/Users/a/Profiles/Team/claude-code") == "Claude Code-credentials-6e6d1b4b", "SHA-256 prefix of the config folder")
        check(Launcher.ownKeychainLogin(team) == nil, "linked (imported) config: never touched")

        print("shell quoting")
        check(shellQuote("it's") == "'it'\\''s'", "single quote escaped")
        check(Importer.expand("~/x") == home + "/x" && Importer.expand("\"$HOME/y\"") == home + "/y", "~ and $HOME expanded")

        print(failures == 0 ? "\nALL TESTS PASSED" : "\n\(failures) TEST(S) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
