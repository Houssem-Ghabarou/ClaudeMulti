# ClaudeMulti for macOS

The macOS version of ClaudeMulti: run several **Claude Desktop** and **Claude Code** accounts side by
side on one Mac. Same profiles idea and same features as the Windows app; the Windows code
(`src/`, `build.ps1`, `scripts/`) is unchanged.

*Unofficial community tool. Not affiliated with or endorsed by Anthropic.*

## Install
1. Download **[ClaudeMulti-macOS.dmg](https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti-macOS.dmg)**
   (all versions: [Releases](https://github.com/Houssem-Ghabarou/ClaudeMulti/releases)), open it, and drag
   **ClaudeMulti** onto **Applications**.
2. Open ClaudeMulti from *Applications*. It is not notarized by Apple (that needs a paid Apple developer
   account), so the first time macOS says it cannot check the app: click **Done**, open
   *System Settings › Privacy & Security*, scroll down to "ClaudeMulti was blocked" and click
   **Open Anyway**, then confirm. This is needed only once.
3. Keep the default profiles folder `~/ClaudeProfiles` (or choose another; a folder that already holds
   other files gets a `ClaudeProfiles` folder inside it), click **New profile…**, and sign in.
   Only folders ClaudeMulti made are shown as profiles (they hold a hidden `.claudemulti-profile` file),
   so other folders next to them are never listed, changed or deleted.

Needs macOS 13 or later (Apple silicon or Intel) and Claude Desktop in `/Applications` or `~/Applications`.

## Features
- Unlimited profiles, each one a folder; open any number of them at the same time
- **Launch Claude** per profile (if it already runs, its window comes to the front instead of a second copy starting)
- **Claude Code terminal** per profile: opens Terminal in the project folder you pick, with that profile's `CLAUDE_CONFIG_DIR`.
  Your global instructions (`~/.claude/CLAUDE.md` and `~/.claude/rules`) keep working in every profile (see below)
- **Resume old chat** (`--resume` / `--continue`) from the profile's past Claude Code projects
- **Import existing** Claude Code setups: `~/.claude-*` folders, launcher scripts (`.sh`, `.command`, `.zsh`) and
  aliases in `~/.zshrc` / `~/.bashrc` that set `CLAUDE_CONFIG_DIR`. Nothing is copied.
- **A colour per profile** (8 colours, each new profile gets one not used yet): Desktop/Dock shortcuts get
  an icon in that colour with the profile name, and the menu bar shows which profile's Claude is in front
  ("● Team"). Choose a colour by right-clicking a profile › **Colour**, or in the menu bar ›
  **Profile colours**. (Claude's own Dock icon is the same for every profile: changing it would mean
  modifying Claude.)
- **Menu bar** item: switch to any profile, choose colours, open Settings. Show it as colour + name,
  colour only, or hide it. With the menu bar on, you can also **hide the Dock icon** (menu-bar app).
- **Desktop shortcut** and **Terminal shortcut** per profile: small signed apps on the Desktop with the
  profile's icon. Drag them into the Dock: one click opens that profile, or brings it to the front.
- **Open at login** (Settings), so sign-in links and the menu bar keep working after a restart
- **Google sign-in that works** for profiles (see below), plus **Paste login link…** as a fallback
- Live **Running** status, **Launch all**, **Delete** (moves the folder to the Trash and can also sign out
  the profile's Claude Code by removing its login from the Keychain; logins of imported setups are never touched)

## Signing in (Google too)
Claude can send a Google sign-in to your web browser, which returns with a `claude://` link. macOS gives
that link to your *main* Claude, so the profile that asked for it would wait forever.

ClaudeMulti fixes it while it is open: when a profile sends a sign-in to the browser, ClaudeMulti
briefly takes `claude://` links, sends the returning link to that profile only, and gives `claude://`
back to Claude straight away. Claude checks a one-time code in the link, so only the profile that
started the sign-in can use it.

- The first time, macOS asks whether **ClaudeMulti may control Claude**. Click **OK**; this is how the
  link is handed to one profile. (Change it later in *System Settings › Privacy & Security › Automation*.)
- Keep ClaudeMulti open during a sign-in (closing its window is fine; it keeps running until you quit it).
- **Continue with email** always works without any of this.
- Fallback: copy the `claude://` link from the browser and use **Paste login link…**.
- Turn it off in **Settings…**.

## How it works on macOS
- Claude Desktop is started with `open -n -a Claude.app --args --user-data-dir=<profiles>/<name>`.
- Running profiles are found by reading each Claude process's arguments (`sysctl KERN_PROCARGS2`).
- A link for a running profile is sent as an Apple Event to that exact process.
- Claude Code: a `claude-code-start.command` script in the profile exports
  `CLAUDE_CONFIG_DIR=<profile>/claude-code` (or the folder you imported) and runs `claude` in Terminal,
  so your normal `~/.claude` is never touched. Each config folder gets its own Keychain login.
- With `CLAUDE_CONFIG_DIR` set, Claude Code stops reading `~/.claude/CLAUDE.md` and `~/.claude/rules`
  (it shows a one-time warning about it). So each time ClaudeMulti opens Claude Code for a profile, it
  adds a small marked block to the profile's own `claude-code/CLAUDE.md` that imports
  `@~/.claude/CLAUDE.md` (your own lines in that file are kept), and links `claude-code/rules` to
  `~/.claude/rules` if the profile has no rules folder of its own. Nothing in `~/.claude` changes, and
  imported setups are left alone. Turn it off in Settings (the block and link are then removed).
  Other parts of `~/.claude` (settings.json, skills, plugins, agents, commands) stay per profile.

Details, measurements and the reasons for this design: [`spike/FINDINGS.md`](spike/FINDINGS.md).

## Command line
```
ClaudeMulti.app/Contents/MacOS/ClaudeMulti --profile Team                        # Claude Desktop for "Team"
ClaudeMulti.app/Contents/MacOS/ClaudeMulti --profile Team --code --dir ~/proj    # Claude Code for "Team" in ~/proj
ClaudeMulti.app/Contents/MacOS/ClaudeMulti --profile Team --url "claude://..."   # hand a login link to "Team"
ClaudeMulti.app/Contents/MacOS/ClaudeMulti --list                                # profiles and which are running
ClaudeMulti.app/Contents/MacOS/ClaudeMulti --profile Team --shortcut [--code]    # coloured Desktop shortcut
```

## Known limits
- Every Claude window is called "Claude" and has Claude's Dock icon; use the coloured shortcuts and
  the menu-bar label to tell profiles apart.
- All Claude instances share one log folder (`~/Library/Logs/Claude`) and machine-wide features
  (Cowork VM, the Chrome extension's native host) may only work well in one instance at a time.
- Each profile has its own `claude_desktop_config.json`, so set up MCP servers in each profile.
- The app is ad-hoc signed, so after you replace it with a new version macOS may ask again whether
  ClaudeMulti may control Claude.
- If two profiles start a browser sign-in at the same moment, the link goes to the one used last;
  sign in one profile at a time (or use Paste login link).
- Sign-in routing depends on how Claude behaves today (its log line and `claude://` handling). If a
  Claude update changes that, use Continue with email or Paste login link.

## Build from source
Needs only the Xcode command-line tools (`xcode-select --install`); no Xcode project.
```bash
./macos/build.sh             # -> macos/dist/ClaudeMulti.app, ClaudeMulti-macOS.dmg, SHA256SUMS-macOS.txt
./macos/build.sh --install   # also copies the app to ~/Applications
./macos/test.sh              # core tests (in a throw-away home folder)
./macos/build.sh --dev       # adds test hooks (CLAUDEMULTI_DEV); for testing only, never release it
VERSION=v1.2.0 ./macos/build.sh   # sets the app version; without it, the one in macos/Info.plist is used
```
Release: publishing a GitHub Release runs [`.github/workflows/macos.yml`](../.github/workflows/macos.yml)
on a Mac runner, which tests, builds and attaches `ClaudeMulti-macOS.dmg` and `SHA256SUMS-macOS.txt` to
it, next to `ClaudeMulti.exe` (no Mac needed). The release tag (for example `v1.2.0`) becomes the app's
version, so it must be numbers only after the `v`. Stable download links:
```
https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti-macOS.dmg
https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti.exe
```

## Uninstall
Turn off *Open at login* in Settings, quit ClaudeMulti and move it to the Trash. Your profile folders
are kept; settings are in `~/Library/Application Support/ClaudeMulti`.
