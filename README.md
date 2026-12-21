<p align="center">
  <img src="assets/logo-512.png" width="128" alt="ClaudeMulti logo">
</p>

<h1 align="center">ClaudeMulti</h1>

<p align="center">
  Use several Claude accounts at the same time on one computer, each in its own window.
</p>

<p align="center"><i>Unofficial community tool. Not affiliated with or endorsed by Anthropic.</i></p>

<p align="center">
  <a href="https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti.exe"><img src="https://img.shields.io/badge/Download_for-Windows-0078D4?style=for-the-badge" alt="Download for Windows"></a>
  &nbsp;
  <a href="https://github.com/Houssem-Ghabarou/ClaudeMulti/releases/latest/download/ClaudeMulti-macOS.dmg"><img src="https://img.shields.io/badge/Download_for-macOS-1D1D1F?style=for-the-badge" alt="Download for macOS"></a>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/houssemghaf"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?logo=buymeacoffee&logoColor=black" alt="Buy me a coffee"></a>
</p>

| | Windows | macOS |
|---|---|---|
| **File** | `ClaudeMulti.exe` (about 140 KB) | `ClaudeMulti-macOS.dmg` |
| **Needs** | Windows with Claude Desktop installed. No admin rights, nothing else to install. | macOS 13 or later, Apple silicon or Intel, with Claude Desktop in Applications. |
| **For Claude Code profiles** | Claude Code installed | Claude Code installed |

Older versions and checksums are on the [Releases](https://github.com/Houssem-Ghabarou/ClaudeMulti/releases) page.

## Screenshots

<table>
  <tr>
    <td align="center"><img src="assets/screenshot.png" width="420" alt="ClaudeMulti on Windows with two profiles"><br>Windows</td>
    <td align="center"><img src="assets/screenshot-macos.png" width="420" alt="ClaudeMulti on macOS"><br>macOS</td>
  </tr>
</table>

## Why use it
- **One window per account.** Claude Desktop runs one account at a time. ClaudeMulti gives each account its own profile, so a work (Team) account and a personal one can stay open side by side. No more signing out and in.
- **Claude Desktop and Claude Code.** Each profile has its own login, settings and chats in both.
- **Google sign-in works.** The sign-in link goes back to the profile that asked for it.
- **Your current setup stays.** Your normal Claude keeps working, and existing Claude Code setups can be imported without copying anything.

## Install

### Windows
1. Download `ClaudeMulti.exe` and run it.
2. If Windows SmartScreen shows "Windows protected your PC", click **More info**, then **Run anyway**. Choose **Yes** to install it for your user (or **No** to run it without installing).
3. Choose a folder for your profiles, click **New profile…**, and sign in.

**Why the warning?** The exe is not code-signed, so Windows does not know the publisher. You can compare the file with `SHA256SUMS.txt` on the Releases page, or [build it yourself](docs/technical.md#build-from-source).

### macOS
1. Download `ClaudeMulti-macOS.dmg`, open it, and drag **ClaudeMulti** onto **Applications**.
2. Open ClaudeMulti. The first time, macOS says it cannot check the app. Click **Done**, open *System Settings › Privacy & Security*, scroll down to "ClaudeMulti was blocked" and click **Open Anyway**, then confirm. You only do this once.
3. Keep the default profiles folder `~/ClaudeProfiles`, click **New profile…**, and sign in.

**Why the warning?** The app is not notarized by Apple, which needs a paid Apple developer account. macOS shows this warning for apps that are not notarized.

## FAQ

**Is it official?**
No. ClaudeMulti is an unofficial community tool, not affiliated with or endorsed by Anthropic. It opens the official Claude app and does not patch or modify it.

**Where is my data stored?**
In folders on your computer. ClaudeMulti has no account or server of its own.
- Each profile is a folder in your profiles folder (on Mac `~/ClaudeProfiles` by default; on Windows the folder you pick, `C:\ClaudeProfiles` is suggested). It holds that profile's Claude sign-in, settings and local data. On Mac, Claude Code's sign-in is kept in the Keychain instead.
- ClaudeMulti's own settings are in `%LOCALAPPDATA%\ClaudeMulti` on Windows and `~/Library/Application Support/ClaudeMulti` on Mac.

**Does it touch my existing Claude?**
Your normal Claude Desktop and Claude Code keep their own login and data, and your `~/.claude` folder is not changed. Profiles run from their own folders. During a Google sign-in, ClaudeMulti passes the browser's link to the right profile. On Mac it borrows Claude's `claude://` links for that moment and then gives them back. On Windows your main Claude may briefly show "That sign-in link can't be used"; you can ignore it.

**Does Google sign-in work?**
Yes. On Mac, click **OK** the first time macOS asks whether ClaudeMulti may control Claude, and keep ClaudeMulti running during the sign-in. If a sign-in ever gets stuck, use **Continue with email**, or copy the `claude://` link from the browser and use **Paste login link…**.

**How do I uninstall?**
- Windows: *Settings → Apps → ClaudeMulti → Uninstall*. If you ran it without installing, delete the exe and the `%LOCALAPPDATA%\ClaudeMulti` folder.
- Mac: turn off *Open at login* in Settings, quit ClaudeMulti, and move it to the Trash.

Your profile folders are kept on both. Delete them yourself if you no longer need them.

## Use responsibly
ClaudeMulti is meant for separate accounts you legitimately own or were given, for example a work (Team) account and a personal one. It does not change how any account works. Each one is signed in by you, in the official Claude app.

Do **not** use it to get around usage limits with extra accounts, to share an account between people, or to return after an account was suspended. Follow Anthropic's [Consumer Terms](https://www.anthropic.com/legal/consumer-terms) and [Usage Policy](https://www.anthropic.com/legal/aup), and your organization's rules for work accounts. You are responsible for how you use your accounts.

## Support the project
ClaudeMulti is free and open source. If it saves you time, you can support its creator with a coffee:

<a href="https://buymeacoffee.com/houssemghaf"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black" alt="Buy me a coffee"></a>

## More
- [Technical details](docs/technical.md): how it works, sign-in, importing setups, command line, known limits, building from source
- [Mac guide](macos/README.md): everything specific to the Mac app
- [Issues](https://github.com/Houssem-Ghabarou/ClaudeMulti/issues): questions and bug reports. Pull requests are welcome.
- [Contributors](https://github.com/Houssem-Ghabarou/ClaudeMulti/graphs/contributors)
- [License](LICENSE): MIT. "Claude" is a trademark of Anthropic, PBC; this project is not affiliated with Anthropic.
