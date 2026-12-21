# ClaudeMulti: technical details

This page explains how ClaudeMulti works, for people who want more than the [README](../README.md).
It covers the Windows app. The Mac app has its own page: [macos/README.md](../macos/README.md).

- [Features](#features)
- [Downloads and checksums](#downloads-and-checksums)
- [Install options (Windows)](#install-options-windows)
- [Signing in (Google works too)](#signing-in-google-works-too)
- [Already using several Claude Code accounts?](#already-using-several-claude-code-accounts)
- [How it works](#how-it-works)
- [Command line](#command-line)
- [Known limits](#known-limits)
- [macOS](#macos)
- [Build from source](#build-from-source)
- [Uninstall](#uninstall)

## Features
- **Unlimited profiles**, stored in a folder you choose (one sub-folder per profile)
- **Claude Desktop** per profile, all running at once, with separate logins, settings, MCP servers and chats
- **Claude Code (terminal)** per profile, with separate logins and settings, opened in Windows Terminal in the project folder you pick
- **Desktop shortcuts** for each profile ("Claude - Team", "Claude Code - Perso")
- Live **Running** status, **Launch all**, and **Delete** (moves the folder to the Recycle Bin)
- **Google sign-in that works**: the browser's `claude://` return link is caught and sent to the profile that asked for it, automatically
- **Import existing Claude Code setups**: detects `~\.claude-*` folders and `.bat`/`.cmd`/`.ps1` launchers that set `CLAUDE_CONFIG_DIR`, and links them as profiles (nothing copied, old chats kept)
- **Resume old chat**: lists a profile's past Claude Code projects and reopens them with `--resume` or `--continue`
- Survives Claude updates: finds the Claude install again on every launch
- **Single ~140 KB exe** that installs itself for your user only, with no admin rights and no dependencies, and has a proper uninstaller

## Downloads and checksums
| Platform | Download | |
|---|---|---|
| **Windows** | [ClaudeMulti.exe](https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti.exe) | single exe, installs for your user |
| **macOS 13+** (Apple silicon and Intel) | [ClaudeMulti-macOS.dmg](https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti-macOS.dmg) | open it and drag ClaudeMulti to Applications ([Mac guide](../macos/README.md)) |

All versions and checksums (`SHA256SUMS.txt`, `SHA256SUMS-macOS.txt`) are on the [Releases](https://github.com/Houssem-Ghabarou/ClaudeMulti/releases) page.

## Install options (Windows)
1. Download `ClaudeMulti.exe` (above).
2. Run it and choose **Yes** to install. This adds a Desktop and Start menu shortcut, plus an entry under *Settings → Apps* for uninstalling.
   Choose **No** to run it as a portable app instead.
3. Pick a folder for your profiles, click **New profile…**, and sign in.

> Windows SmartScreen may warn that the app is from an unknown publisher, because the exe is not code-signed. Click **More info → Run anyway**, or build it yourself from source (below).

## Signing in (Google works too)
Claude's Google sign-in goes through your web browser, which returns with a `claude://` link. Windows always gives that link to your *main* Claude, which ignores it, so the profile that asked for it would wait forever.

ClaudeMulti fixes this automatically. While a profile is waiting for a browser sign-in, a small background helper watches for the moment Windows hands the link to Claude, reads it, and forwards it to the waiting profile. You see a "Sign-in sent to profile …" notification. Your main Claude may briefly show "That sign-in link can't be used"; ignore it.

- The helper runs only while profiles are open, and it only watches during a sign-in.
- **Continue with email** (a code typed in the app) never leaves the window, so it always works.
- Fallback: copy the `claude://` link from the browser and use **Paste login link…**.

## Already using several Claude Code accounts?
If you already run Claude Code with launchers like this:
```bat
set CLAUDE_CONFIG_DIR=%USERPROFILE%\.claude-perso
claude
```
click **Import existing…**. ClaudeMulti finds those setups (the `~\.claude-*` folders, plus the launcher scripts in a folder you pick), shows how many chats each has, and links them as profiles. Nothing is copied or moved: your logins, history and own scripts keep working exactly as before. Then **Resume old chat…** reopens any past project.

## How it works
- **Claude Desktop** is an Electron app. Its single-instance lock and all its data are tied to its *user data folder*, and ClaudeMulti starts it with
  `claude.exe --user-data-dir="<profiles>\<name>"`.
- **Claude Code** reads `CLAUDE_CONFIG_DIR`. ClaudeMulti opens a terminal with
  `CLAUDE_CONFIG_DIR=<profiles>\<name>\claude-code` (or the existing folder you imported), so your normal `~\.claude` is never touched.
- **Google sign-in**: when Windows hands a `claude://` link to Claude, it briefly starts `claude.exe -- claude://…`. While a profile's log shows it is waiting for a browser sign-in, ClaudeMulti reads that command line and re-sends the link to the waiting profile with `--user-data-dir`. Claude checks a one-time code in the link, so only the profile that started the sign-in can use it.

Nothing in Claude is patched or modified.

## Command line
```
ClaudeMulti.exe --profile Team                          # open Claude Desktop for "Team"
ClaudeMulti.exe --profile Team --code --dir C:\proj     # Claude Code for "Team" in C:\proj
ClaudeMulti.exe --profile Team --url "claude://..."     # hand a login link to "Team"
ClaudeMulti.exe --install | --uninstall
```
The Mac command line is in [macos/README.md](../macos/README.md#command-line).

## Known limits
- Every window is titled "Claude" and they share one taskbar group.
- Features that use machine-wide services (Cowork VM, the Chrome extension's native host) may only work well in one instance at a time.
- Each profile has its own `claude_desktop_config.json`, so set up MCP servers in each profile.
- On Windows, works with MSIX and older installs of Claude Desktop. The Mac version has its own notes in [macos/README.md](../macos/README.md#known-limits).

## macOS
A native Mac app with the same features (plus profile colours and a menu-bar item) lives in
[`macos/`](../macos/): install, features and how it works are in [macos/README.md](../macos/README.md).
It is separate code (Swift), so nothing in the Windows app changes. GitHub Actions builds the Mac
DMG and attaches it to every published release ([`.github/workflows/macos.yml`](../.github/workflows/macos.yml)).

## Build from source
Needs only Windows; the C# compiler ships with the OS. Python and Pillow are only needed to regenerate the logo.
```powershell
powershell -ExecutionPolicy Bypass -File build.ps1    # -> dist\ClaudeMulti.exe + SHA256SUMS.txt
```
A script-only version (PowerShell) is in [`scripts/`](../scripts/).

To build the Mac app, see [macos/README.md](../macos/README.md#build-from-source).

## Uninstall
*Settings → Apps → ClaudeMulti → Uninstall*, or run `ClaudeMulti.exe --uninstall`. Your profile folders are kept; delete them yourself if you no longer need them.

On a Mac, see [macos/README.md](../macos/README.md#uninstall).
