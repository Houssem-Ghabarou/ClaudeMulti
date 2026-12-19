# ClaudeMulti on macOS: findings

Tested on macOS 27.2.1 (Apple silicon), Claude Desktop **19.39161.4** (`com.anthropic.claudefordesktop`),
Claude Code **2.1.352 / 2.1.353**. All test profiles lived in `~/ClaudeProfilesTest`; the normal Claude
profile and `~/.claude` were not used. Paths below are shortened to `~`. Reproduce with `./check.sh`.

## Summary

| Question | Result |
|---|---|
| a. Find Claude Desktop | ✅ `/Applications/Claude.app`, bundle id `com.anthropic.claudefordesktop`, claims `claude:` |
| b. Second instance with its own profile | ✅ Separate process, own data folder, the normal Claude keeps running |
| b'. Starting a profile that is **already running** | ⚠️ Starts a **second full Claude on the same folder** (no lock). The app must check first |
| c. Which profiles run (replaces WMI) | ✅ Read each process's argv (`sysctl KERN_PROCARGS2`); `ps` breaks on paths with spaces |
| Logs per profile | ❌ All instances write to the shared `~/Library/Logs/Claude/main.log` (no `logs/` in the profile) |
| d. Who receives `claude://` | ✅ `/Applications/Claude.app` (explicit LaunchServices entry). Claude **re-registers itself on every start** |
| e. Claude Code per profile | ✅ `CLAUDE_CONFIG_DIR` gives its own config; Keychain uses `Claude Code-credentials-<8 hex>` per folder (see below) |
| 3. Link as a command-line argument to a running profile | ❌ Not delivered, and it starts a duplicate instance on the same folder |
| 3. `open -n -a Claude.app <link> --args --user-data-dir=…` | ✅ New instance starts and receives the link (cold start only) |
| 3. Apple Event `GURL` sent to one **pid** | ✅ Exactly that instance receives the link. This is the Mac version of `StartDesktop(dir, link)` |

## Evidence

### a. Claude Desktop
```
$ ./check.sh detect
app:       /Applications/Claude.app
version:   19.39161.4
bundle id: com.anthropic.claudefordesktop
schemes:   claude -- msauth.com.anthropic.claudefordesktop
```
Two other Anthropic apps on this Mac claim other schemes and do not compete: "Claude Code URL Handler"
(`claude-cli`) and "Claude Duet" (`aibo`).

### b. Second instance
```
$ "/Applications/Claude.app/Contents/MacOS/Claude" --user-data-dir="$HOME/ClaudeProfilesTest/test1" &
$ ps -axww -o pid=,command= | grep "Claude.app/Contents/MacOS/Claude" | grep -v -- --type=
 2845 /Applications/Claude.app/Contents/MacOS/Claude                                       <- normal Claude, untouched
 6342 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=~/ClaudeProfilesTest/test1
```
The folder filled with its own data (`Cookies`, `Local Storage`, `IndexedDB`, `config.json`,
`claude_desktop_config.json`, … 40+ entries). There is **no** `logs/` folder: `lsof -p 6342` shows the
instance writing to `~/Library/Logs/Claude/main.log`, `mcp.log`, `claude.ai-web.log`, the same files as
the normal Claude. Windows' `LoginHelper.PendingSince(<profile>\logs\main.log)` cannot be ported as is.

`open -n -a /Applications/Claude.app --args --user-data-dir=…` works the same way and is the better
launcher (LaunchServices knows the app, Dock icon, activation).

**Duplicate start.** Running the same command again for test1, which was already running, did *not*
hand off: a second process (pid 6778) stayed up on the same folder and logged
`Could not open the quota database, resetting`. Reading Claude's code explains it: the Mac
"is this folder already open?" hand-off (`running-app.lock`, `askMacAppToReopen`, `handToMacApp`) only
runs when `process.argv.length === 1`, i.e. when Claude is started **without** arguments. With
`--user-data-dir` nothing stops a second instance. ClaudeMulti therefore checks the running profiles
first and brings the existing window forward (and guards against double clicks for 15 s).

### c. Running profiles without WMI
`ps` prints arguments without quotes, so `--user-data-dir=/Users/x/Claude Profiles/Client A` cannot be
cut out with the Windows regex. Two working approaches:
- the script (`./check.sh running`) compares each known profile folder with the command line;
- the app reads the exact argv with `sysctl(KERN_PROCARGS2)` and keeps main processes only
  (`…/Claude.app/Contents/MacOS/Claude` without `--type=`), tested with a folder named `test 2`:
```
$ ClaudeMulti --list
test 2   running (pid 9772)
test1    running (pid 6342)
test3    running (pid 7720)
```

### d. claude:// handler
```
$ ./check.sh handler
default app: /Applications/Claude.app
-- explicit LaunchServices entry:
   LSHandlerRoleAll = "com.anthropic.claudefordesktop";
```
Claude calls `setAsDefaultProtocolClient("claude")` with `keepExistingDefault:false` while its main
window loads (`deep_link:register_client`), i.e. **every instance takes the handler back on start**.
Because the entry is explicit, merely installing another app that declares `claude:` does not take
links away from Claude (verified: after building ClaudeMulti.app the default stayed Claude.app).

### e. Claude Code
```
$ claude --version
2.1.352 (Claude Code)
$ security dump-keychain | grep '"svce"' | grep -i claude     # names only
   Claude Code-credentials                 <- default ~/.claude
   Claude Code-credentials-<8 hex>          (46 such entries, one per config folder used so far)
   Claude Safe Storage                     <- Claude Desktop's encryption key, one for ALL profiles
```
Claude Code started with `CLAUDE_CONFIG_DIR=~/ClaudeProfilesTest/test1/claude-code` wrote its own
`.claude.json`, `sessions/`, `cache/` there. The Keychain suffix is the first 8 hex digits of
SHA-256(config folder path). **Confirmed with two real accounts:** after `/login` in two profiles
(a personal account and a Team account), exactly the predicted entries appeared
(`Claude Code-credentials-<8 hex>`, matching the hash of each profile's `claude-code` path), each
`.claude.json` holds a different account and organization, and the default `Claude Code-credentials`
(for `~/.claude`) was not changed.
Deleting a profile therefore offers to remove that profile's own entry too (never for imported setups).

"Claude Safe Storage" is one Keychain item shared by every Claude Desktop instance (Electron names it
after the app). That is fine: it is a local encryption key, not an account login.

### 3. Sign-in links
| Try | Result |
|---|---|
| `Claude --user-data-dir=…/test1 "claude://resume?session=…"` while test1 runs | Nothing in the log; a duplicate instance starts (see b). **Do not use.** |
| `open -n -a Claude.app "claude://resume?session=spike-cold" --args --user-data-dir=…/test3` (test3 not running) | test3 starts and logs `Resume deep link: missing or invalid session` → link delivered |
| `sendurl 6342 "claude://resume?session=spike-ae-test"` (Apple Event GURL to the pid) | `Resume deep link: missing or invalid session` → delivered to that instance only |

(`claude://resume?session=<invalid>` is a harmless probe: Claude only logs a warning.)

**How Claude signs in with Google on macOS** (read from `app.asar`, version above):
1. If an in-app sign-in sheet (ASWebAuthenticationSession) is possible, Claude uses it, and the
   callback returns straight to the process that asked. No routing needed.
2. Claude skips the sheet and uses the **system browser** for Google when it is the `claude://`
   handler (and a feature flag allows it). It then logs `[Auth] Using system browser for: /login/…`,
   and the browser returns with `claude://login/google-auth?…`, which macOS hands to Claude.app, so it lands in the
   normal Claude. If Claude is *not* the handler it logs `Not the claude:// handler; keeping ASWebAuth`.
3. Claude checks a one-time code in the link; another instance answers
   `Google sign-in code does not answer a sign-in this app started; ignoring`.

On this Mac the normal Claude used path 2 (three `Using system browser for` lines, no ASWebAuth).

## Recommended architecture: native Swift app (built), not a zsh script

A zsh script can launch profiles, but it cannot **receive** `claude://` links: only an `.app` bundle with
`CFBundleURLTypes` can be a URL handler, and it needs AppKit to send an Apple Event to one pid and to
know which Claude window was used last. So the Mac version is a small SwiftUI app in `macos/`, built with
`swiftc` only (no Xcode project), the same "no SDK" spirit as `build.ps1`. The Windows code is not
touched.

| Windows (src/ClaudeMulti.cs) | macOS (macos/Sources) |
|---|---|
| MSIX / Squirrel lookup | `/Applications/Claude.app`, `~/Applications`, or by bundle id |
| `claude.exe --user-data-dir=…` | `open -n -a Claude.app --args --user-data-dir=…`; if running: bring to front |
| WMI `Win32_Process.CommandLine` | `proc_listallpids` + `sysctl(KERN_PROCARGS2)` |
| `claude.exe --user-data-dir=… -- <link>` | Apple Event GURL to the profile's pid (cold start: `open -n … <link> --args …`) |
| LoginHelper (catch `claude.exe -- claude://…`) | LinkRouter (below) |
| Windows Terminal + `.cmd` | Terminal + `.command` script (`CLAUDE_CONFIG_DIR` exported) |
| `.lnk` shortcuts | small AppleScript apps on the Desktop (`osacompile`) |
| Recycle Bin | Trash |
| `.bat/.cmd/.ps1` import | `.sh/.command/.zsh` scripts + `alias … CLAUDE_CONFIG_DIR=…` in `~/.zshrc` etc. |

### Sign-in link routing (LinkRouter.swift)
1. ClaudeMulti remembers which Claude window was activated last (`NSWorkspace.didActivateApplication`):
   that is where the user clicked "Continue with Google".
2. It follows `~/Library/Logs/Claude/main.log`. On `[Auth] Using system browser for`, if the last
   Claude window was a **profile**, that profile is "waiting" (30 min, Claude's code lifetime).
3. While a profile waits, ClaudeMulti makes itself the `claude://` handler
   (`NSWorkspace.setDefaultApplication`, no prompt on this macOS), and takes it again if a Claude
   start grabbed it back.
4. The browser's `claude://login/…` link arrives at ClaudeMulti → Apple Event GURL to that profile's
   pid → `claude://` goes back to Claude.app at once. Any other link is passed to the normal Claude.
5. Claude's one-time code check means a wrong guess cannot sign in the wrong profile; "Paste login
   link…" stays as the manual fallback.

Tested without a real Google account: ClaudeMulti on a test copy of the log, test1 brought to front,
the `[Auth]` line appended, then a browser-style `open "claude://login/google-auth?code=…"`:
```
ClaudeMulti: profile ~/ClaudeProfilesTest/test1 (pid 6342) is waiting for a browser sign-in
             (handler is now ClaudeMulti.app)
ClaudeMulti: received a claude:// link (sign-in)
ClaudeMulti: sign-in link sent to pid 6342
Claude log:  [warn] Google sign-in code does not answer a sign-in this app started; ignoring   <- test1 checked the (fake) code
handler after: /Applications/Claude.app
```
**Real Google sign-in, confirmed** (a new profile created with *New profile…*, ClaudeMulti started from
Finder, a personal Google account):
```
Claude log:  [Auth] Using system browser for: /login/app-google-auth
ClaudeMulti: profile ~/ClaudeProfilesTest/Personal (pid 13686) is waiting for a browser sign-in
ClaudeMulti: received a claude:// link (sign-in)
ClaudeMulti: sign-in link sent to pid 13686
Claude log:  [window-size] verified sign-in: growing ahead of app load        <- one second later
handler after: /Applications/Claude.app
```
A second profile signed in to a Team account in its own window at the same time; that sign-in did not
use the browser hand-off, so no routing was needed.

## Risks and limits
- It relies on Claude internals that can change: the `[Auth] Using system browser for` log line, the
  shared log path, and Claude taking `claude://` on start. If they change, sign-in falls back to
  "Continue with email" (always works) or "Paste login link…".
- The first Apple Event triggers macOS's "ClaudeMulti wants to control Claude" prompt; it must be
  allowed once (System Settings › Privacy & Security › Automation).
- Machine-wide features (Cowork VM, Chrome extension native host, `~/Library/Logs/Claude`) are shared
  by all profiles, as on Windows.
- The app is ad-hoc signed, not notarized: first start needs right-click › Open (or System Settings ›
  Privacy & Security › Open Anyway).

## Release check (DMG)
`build.sh` makes `ClaudeMulti-macOS.dmg` (app + Applications link, 0.7 MB) with `hdiutil` only. A copy
taken from the mounted DMG with a `com.apple.quarantine` flag, like a browser download, has a valid
ad-hoc signature (`codesign --verify --deep --strict`) but `spctl --assess` answers **rejected**: users
must click *Open Anyway* once (README › Install). Notarization (Apple Developer account) would remove
that step. The release binary contains none of the test hooks (`CLAUDEMULTI_DEV` only in `test.sh` /
`build.sh --dev`).

First launch on a clean Mac (no `config.ini`): AppKit skips `NSAlert.runModal` / `NSOpenPanel.runModal`
when called inside SwiftUI's view update, such as `.onAppear` (log: "Suppressing invocation of
-[NSAlert runModal] ... inside a transaction"). The call returns at once, so the welcome questions read
as "No" and the app quit without a window. The first-run questions now run on the next main-queue turn.
Measured with a small test app: a dialog from `.onAppear` is suppressed; from `.onAppear` +
`DispatchQueue.main.async`, a Button action or a Toggle binding it opens normally. Always test a release
with no `~/Library/Application Support/ClaudeMulti` folder.

Profiles folder: listing every sub-folder as a profile (as the Windows version does) breaks when the
user picks a folder that holds other things, such as a projects folder. Its sub-folders showed up as
profiles, got a `profile-color.txt` written into them, and *Delete profile…* would have trashed them. On
macOS a profile is now a folder holding the hidden marker `.claudemulti-profile` (written by New
profile, Import, Launch and the CLI), or, for profiles made before the marker existed, `claude-code`,
`claude-code-link.txt`, `claude-code-start.command`, `code-last-dir.txt` or Claude's `Local State`.
A folder with other files is never turned into a profile. First start offers `~/ClaudeProfiles` in one
click; a chosen folder that is not empty and holds no profiles gets a `ClaudeProfiles` folder inside it.

Desktop shortcuts are AppleScript applets. One built the old way (icon pasted on top of the signed
applet) stalled at launch behind a system dialog; the cause was not confirmed. They are now built so
they stay validly signed: the icon goes inside (`applet.icns`, asset catalog removed), `LSUIElement`
(no Dock bounce), then a fresh ad-hoc signature (`codesign --verify --deep --strict` passes). Rebuilt
shortcuts launch cleanly, also when ClaudeMulti is not running (it then starts in the background for
sign-in routing; one instance only). They find ClaudeMulti by bundle id, so they keep working after the
app moves or updates.

## Global instructions in Claude Code profiles
With `CLAUDE_CONFIG_DIR` set, Claude Code (2.1.353) shows once per config folder: "~/.claude/CLAUDE.md
and ~/.claude/rules no longer load here because CLAUDE_CONFIG_DIR is set" (remembered as
`seenNotifications.home-instructions-not-loaded` in that folder's `.claude.json`). Tested in a pty with
`--debug` on a throw-away config folder:
- no `CLAUDE.md` in the config folder: warning shown, only the project CLAUDE.md loads;
- `CLAUDE.md` = ClaudeMulti's block importing `@~/.claude/CLAUDE.md`: no warning, and the log shows
  `[User] ~/.claude/CLAUDE.md (included by <config>/CLAUDE.md)`; the HTML comment markers are not
  counted (21 chars = the import line only);
- `rules` linked to a rules folder: its files load as `[User]` rules.
Claude Code refuses to load a CLAUDE.md under a session scratchpad folder, so such tests must use a
normal folder.

