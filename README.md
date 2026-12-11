<p align="center">
  <img src="assets/logo-512.png" width="128" alt="ClaudeMulti logo">
</p>

<h1 align="center">ClaudeMulti</h1>

<p align="center">
  Run several <b>Claude Desktop</b> and <b>Claude Code</b> accounts side by side on one Windows PC.<br>
  Team, Perso, Client A, Client B… each in its own window, each signed in to its own account.
</p>

<p align="center"><i>Unofficial community tool. Not affiliated with or endorsed by Anthropic.</i></p>

---

## Why
Claude Desktop runs one account at a time. If you have a work (Team) account and a personal one, you keep signing out and in. ClaudeMulti gives every account its own **profile**, and you can open any number of them at the same time.

## Features
- **Unlimited profiles**, stored in a folder you choose (one sub-folder per profile)
- **Claude Desktop** per profile, all running at once, with separate logins, settings, MCP servers and chats
- **Claude Code (terminal)** per profile, with separate logins and settings, opened in Windows Terminal in the project folder you pick
- **Desktop shortcuts** for each profile ("Claude - Team", "Claude Code - Perso")
- Live **Running** status, **Launch all**, and **Delete** (moves the folder to the Recycle Bin)
- **Paste login link**: sends a browser `claude://` sign-in link to the right profile
- Survives Claude updates: finds the Claude install again on every launch
- **Single 120 KB exe** that installs itself for your user only, with no admin rights and no dependencies, and has a proper uninstaller

## Install
1. Download `ClaudeMulti.exe` from [Releases](../../releases).
2. Run it and choose **Yes** to install. This adds a Desktop and Start menu shortcut, plus an entry under *Settings → Apps* for uninstalling.
   Choose **No** to run it as a portable app instead.
3. Pick a folder for your profiles, click **New profile…**, and sign in.

> Windows SmartScreen may warn that the app is from an unknown publisher, because the exe is not code-signed. Click **More info → Run anyway**, or build it yourself from source (below).

## Sign-in tip
Sign in **inside the Claude window**; email plus code works best. If you sign in through your web browser instead, the browser hands the `claude://` link to your *main* Claude. Copy that link from the browser, select the profile, and use **Paste login link…**.

## How it works
- **Claude Desktop** is an Electron app. Its single-instance lock and all its data are tied to its *user data folder*, and ClaudeMulti starts it with
  `claude.exe --user-data-dir="<profiles>\<name>"`.
- **Claude Code** reads `CLAUDE_CONFIG_DIR`. ClaudeMulti opens a terminal with
  `CLAUDE_CONFIG_DIR=<profiles>\<name>\claude-code`, so your normal `~\.claude` is never touched.

Nothing in Claude is patched or modified.

## Command line
```
ClaudeMulti.exe --profile Team                          # open Claude Desktop for "Team"
ClaudeMulti.exe --profile Team --code --dir C:\proj     # Claude Code for "Team" in C:\proj
ClaudeMulti.exe --profile Team --url "claude://..."     # hand a login link to "Team"
ClaudeMulti.exe --install | --uninstall
```

## Known limits
- Every window is titled "Claude" and they share one taskbar group.
- Features that use machine-wide services (Cowork VM, the Chrome extension's native host) may only work well in one instance at a time.
- Each profile has its own `claude_desktop_config.json`, so set up MCP servers in each profile.
- Windows only (MSIX and older installs of Claude Desktop).

## Build from source
Needs only Windows; the C# compiler ships with the OS. Python and Pillow are only needed to regenerate the logo.
```powershell
powershell -ExecutionPolicy Bypass -File build.ps1    # -> dist\ClaudeMulti.exe + SHA256SUMS.txt
```
A script-only version (PowerShell) is in [`scripts/`](scripts/).

## Uninstall
*Settings → Apps → ClaudeMulti → Uninstall*, or run `ClaudeMulti.exe --uninstall`. Your profile folders are kept; delete them yourself if you no longer need them.

## License
MIT. "Claude" is a trademark of Anthropic, PBC; this project is not affiliated with Anthropic.
