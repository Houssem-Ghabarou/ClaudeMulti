// ClaudeMulti - run several independent Claude Desktop / Claude Code instances on one Windows PC.
//
// Each profile is a folder. Claude Desktop is started with --user-data-dir=<profile>,
// Claude Code with CLAUDE_CONFIG_DIR=<profile>\claude-code, so every profile has its
// own account, settings and data, and they all run side by side.
//
// Built with the C# compiler that ships with Windows (.NET Framework 4.x) - see build.ps1.
// Written in C# 5 on purpose so it compiles without any SDK.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Management;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("ClaudeMulti")]
[assembly: AssemblyProduct("ClaudeMulti")]
[assembly: AssemblyDescription("Run multiple Claude Desktop and Claude Code profiles side by side")]
[assembly: AssemblyCompany("ClaudeMulti contributors")]
[assembly: AssemblyCopyright("MIT License")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace ClaudeMulti
{
    static class App
    {
        public const string Name = "ClaudeMulti";
        public const string Version = "1.0.0";
        public const string RepoUrl = "https://github.com/Houssem-Ghabarou/ClaudeMulti";

        public static readonly string LocalAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        public static readonly string DataDir = Path.Combine(LocalAppData, Name);
        public static readonly string InstallDir = Path.Combine(LocalAppData, "Programs", Name);
        public static readonly string InstalledExe = Path.Combine(InstallDir, Name + ".exe");
        public static readonly string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\" + Name;

        public static bool IsInstalledCopy
        {
            get { return string.Equals(Path.GetFullPath(Application.ExecutablePath), Path.GetFullPath(InstalledExe), StringComparison.OrdinalIgnoreCase); }
        }

        /// The exe that shortcuts should point at.
        public static string LauncherExe
        {
            get { return File.Exists(InstalledExe) ? InstalledExe : Application.ExecutablePath; }
        }

        public static void Error(string msg)
        {
            MessageBox.Show(msg, Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }

        [STAThread]
        static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            var a = Args.Parse(args);
            try
            {
                if (a.Has("uninstall")) { Installer.Uninstall(); return 0; }
                if (a.Has("install")) { Installer.Install(true); return 0; }

                var cfg = Config.Load();
                if (a.Has("login-helper")) { if (!string.IsNullOrEmpty(cfg.Root)) LoginHelper.Run(cfg); return 0; }
                string profile = a.Get("profile");
                if (profile != null)
                {
                    if (string.IsNullOrEmpty(cfg.Root)) throw new Exception("No profiles folder set yet. Open " + Name + " first.");
                    if (!Profiles.IsValidName(profile)) throw new Exception("Invalid profile name: " + profile);
                    string dir = Profiles.Dir(cfg.Root, profile);
                    if (a.Has("code")) Launcher.StartCode(dir, profile, a.Get("dir"));
                    else Launcher.StartDesktop(dir, a.Get("url"));
                    return 0;
                }

                // Offer to install when started from a download folder.
                if (!IsInstalledCopy && !cfg.AskedInstall)
                {
                    cfg.AskedInstall = true; cfg.Save();
                    var r = MessageBox.Show(
                        "Install " + Name + " on this PC?\n\n" +
                        "Yes: installs for your user only (no admin needed), adds a Desktop and Start menu shortcut, " +
                        "and an uninstall entry in Windows Settings.\n\n" +
                        "No: run it as a portable app from here.",
                        Name, MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
                    if (r == DialogResult.Cancel) return 0;
                    if (r == DialogResult.Yes)
                    {
                        Installer.Install(false);
                        Process.Start(InstalledExe);
                        return 0;
                    }
                }

                if (string.IsNullOrEmpty(cfg.Root))
                {
                    if (!MainForm.FirstRun(cfg)) return 0;
                }
                Application.Run(new MainForm(cfg));
                return 0;
            }
            catch (Exception ex)
            {
                Error(ex.Message);
                return 1;
            }
        }
    }

    // ------------------------------------------------------------------ args
    class Args
    {
        readonly Dictionary<string, string> map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        public static Args Parse(string[] argv)
        {
            var a = new Args();
            for (int i = 0; i < argv.Length; i++)
            {
                string s = argv[i];
                if (!s.StartsWith("-")) continue;
                string key = s.TrimStart('-');
                string val = "";
                if (i + 1 < argv.Length && !argv[i + 1].StartsWith("-")) { val = argv[++i]; }
                a.map[key] = val;
            }
            return a;
        }
        public bool Has(string k) { return map.ContainsKey(k); }
        public string Get(string k)
        {
            string v;
            if (!map.TryGetValue(k, out v) || v == "") return null;
            return v;
        }
    }

    // ------------------------------------------------------------------ config
    class Config
    {
        public string Root = "";
        public string ScanFolder = "";
        public bool AskedInstall;

        static string FilePath { get { return Path.Combine(App.DataDir, "config.ini"); } }

        public static Config Load()
        {
            var c = new Config();
            try
            {
                if (File.Exists(FilePath))
                {
                    foreach (var line in File.ReadAllLines(FilePath))
                    {
                        int i = line.IndexOf('=');
                        if (i <= 0) continue;
                        string k = line.Substring(0, i).Trim(), v = line.Substring(i + 1).Trim();
                        if (k == "root") c.Root = v;
                        else if (k == "askedInstall") c.AskedInstall = v == "1";
                        else if (k == "scanFolder") c.ScanFolder = v;
                    }
                }
            }
            catch { }
            return c;
        }

        public void Save()
        {
            Directory.CreateDirectory(App.DataDir);
            File.WriteAllLines(FilePath, new[] { "root=" + Root, "scanFolder=" + ScanFolder, "askedInstall=" + (AskedInstall ? "1" : "0") });
        }
    }

    // ------------------------------------------------------------------ profiles
    static class Profiles
    {
        static readonly Regex NameRx = new Regex(@"^[A-Za-z0-9][A-Za-z0-9 _\-]{0,40}$");

        public static bool IsValidName(string n) { return n != null && NameRx.IsMatch(n); }
        public static string Dir(string root, string name) { return Path.Combine(root, name); }

        public static List<string> List(string root)
        {
            if (string.IsNullOrEmpty(root) || !Directory.Exists(root)) return new List<string>();
            return Directory.GetDirectories(root)
                .Select(d => Path.GetFileName(d))
                .Where(IsValidName)
                .OrderBy(n => n, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        static string Norm(string p) { return p.TrimEnd('\\').ToLowerInvariant(); }

        /// user-data-dir of every running Claude Desktop main process.
        public static HashSet<string> RunningDirs()
        {
            var set = new HashSet<string>();
            var rx = new Regex("--user-data-dir=\"?([^\"]+?)\"?(\\s|$)");
            try
            {
                using (var s = new ManagementObjectSearcher("SELECT CommandLine FROM Win32_Process WHERE Name='claude.exe'"))
                {
                    foreach (ManagementObject o in s.Get())
                    {
                        var cl = o["CommandLine"] as string;
                        if (cl == null || cl.Contains("--type=")) continue;
                        var m = rx.Match(cl);
                        if (m.Success) set.Add(Norm(m.Groups[1].Value));
                    }
                }
            }
            catch { }
            return set;
        }

        public static bool IsRunning(HashSet<string> running, string dir) { return running.Contains(Norm(dir)); }
    }

    // ------------------------------------------------------------------ launching
    static class Launcher
    {
        /// Finds Claude Desktop. Resolved on every launch because updates change the folder.
        public static string FindClaudeExe()
        {
            // MSIX install: the package repository lists the install folder.
            try
            {
                const string repo = @"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages";
                using (var k = Registry.CurrentUser.OpenSubKey(repo))
                {
                    if (k != null)
                    {
                        var best = k.GetSubKeyNames()
                            .Where(n => n.StartsWith("Claude_", StringComparison.OrdinalIgnoreCase))
                            .Select(n => new { Name = n, Ver = ParseVer(n.Split('_')[1]) })
                            .OrderByDescending(x => x.Ver)
                            .ToList();
                        foreach (var b in best)
                        {
                            using (var pk = k.OpenSubKey(b.Name))
                            {
                                var root = pk == null ? null : pk.GetValue("PackageRootFolder") as string;
                                if (root == null) continue;
                                foreach (var rel in new[] { @"app\claude.exe", "claude.exe" })
                                {
                                    var p = Path.Combine(root, rel);
                                    if (File.Exists(p)) return p;
                                }
                            }
                        }
                    }
                }
            }
            catch { }

            // Older Squirrel installer: %LOCALAPPDATA%\AnthropicClaude\app-x.y.z\claude.exe
            var sq = Path.Combine(App.LocalAppData, "AnthropicClaude");
            if (Directory.Exists(sq))
            {
                var app = Directory.GetDirectories(sq, "app-*")
                    .OrderByDescending(d => ParseVer(Path.GetFileName(d).Substring(4)))
                    .Select(d => Path.Combine(d, "claude.exe"))
                    .FirstOrDefault(File.Exists);
                if (app != null) return app;
            }
            throw new Exception("Claude Desktop was not found on this PC.\nInstall it from claude.ai/download first.");
        }

        static Version ParseVer(string s)
        {
            Version v;
            return Version.TryParse(s, out v) ? v : new Version(0, 0);
        }

        public static void StartDesktop(string profileDir, string loginUrl)
        {
            var exe = FindClaudeExe();
            Directory.CreateDirectory(profileDir);
            string args = "--user-data-dir=\"" + profileDir + "\"";
            // Same form Windows uses for claude:// links: "--" then the link.
            if (!string.IsNullOrEmpty(loginUrl)) args += " -- \"" + loginUrl + "\"";
            var psi = new ProcessStartInfo(exe, args) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(exe) };
            Process.Start(psi);
            if (string.IsNullOrEmpty(loginUrl)) LoginHelper.EnsureRunning();
        }

        // ---- Claude Code

        public static string FindClaudeCode()
        {
            var names = new[] { "claude.exe", "claude.cmd" };
            var dirs = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';').ToList();
            dirs.Add(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), @".local\bin"));
            dirs.Add(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "npm"));
            foreach (var d in dirs)
            {
                if (string.IsNullOrWhiteSpace(d)) continue;
                foreach (var n in names)
                {
                    try
                    {
                        var p = Path.Combine(d.Trim().Trim('"'), n);
                        if (File.Exists(p)) return p;
                    }
                    catch { }
                }
            }
            return null;
        }

        public const string DefaultConfig = "default";   // link value: use Claude Code's normal ~\.claude

        static string LinkFile(string profileDir) { return Path.Combine(profileDir, "claude-code-link.txt"); }

        /// The profile's Claude Code config folder: a linked existing one, "default", or <profile>\claude-code.
        public static string CodeConfigDir(string profileDir)
        {
            try
            {
                var f = LinkFile(profileDir);
                if (File.Exists(f))
                {
                    var v = File.ReadAllText(f).Trim();
                    if (v.Length > 0) return v;
                }
            }
            catch { }
            return Path.Combine(profileDir, "claude-code");
        }

        public static bool IsLinked(string profileDir) { return File.Exists(LinkFile(profileDir)); }

        public static void LinkCodeConfig(string profileDir, string configDir)
        {
            Directory.CreateDirectory(profileDir);
            File.WriteAllText(LinkFile(profileDir), configDir);
        }

        /// Where the sessions ("projects") of a config live.
        public static string ProjectsDir(string configDir)
        {
            if (configDir == DefaultConfig)
                configDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude");
            return Path.Combine(configDir, "projects");
        }

        public static string LastCodeDir(string profileDir)
        {
            try
            {
                var f = Path.Combine(profileDir, "code-last-dir.txt");
                if (File.Exists(f))
                {
                    var d = File.ReadAllText(f).Trim();
                    if (d.Length > 0 && Directory.Exists(d)) return d;
                }
            }
            catch { }
            return Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        }

        public static void StartCode(string profileDir, string name, string workDir)
        {
            StartCode(profileDir, name, workDir, null);
        }

        public static void StartCode(string profileDir, string name, string workDir, string claudeArgs)
        {
            var claude = FindClaudeCode();
            if (claude == null)
                throw new Exception("Claude Code (the 'claude' command) is not installed.\n\nInstall it from https://claude.com/claude-code and try again.");

            if (string.IsNullOrEmpty(workDir)) workDir = LastCodeDir(profileDir);
            if (!Directory.Exists(workDir)) throw new Exception("Folder not found: " + workDir);
            workDir = Path.GetFullPath(workDir);

            var cfgDir = CodeConfigDir(profileDir);
            bool useDefault = cfgDir == DefaultConfig;
            if (!useDefault) Directory.CreateDirectory(cfgDir);
            Directory.CreateDirectory(profileDir);
            File.WriteAllText(Path.Combine(profileDir, "code-last-dir.txt"), workDir);

            // A small start script keeps the environment inside the new terminal, so
            // running "claude" again in that window stays on this profile.
            var script = Path.Combine(profileDir, "claude-code-start.cmd");
            var sb = new StringBuilder();
            sb.AppendLine("@echo off");
            // "default" means Claude Code's normal setup: the variable must be unset
            // (its global .claude.json then lives in the home folder, not in ~\.claude).
            sb.AppendLine(useDefault ? "set CLAUDE_CONFIG_DIR=" : "set \"CLAUDE_CONFIG_DIR=" + CmdEscape(cfgDir) + "\"");
            sb.AppendLine("title Claude Code - " + name);
            sb.AppendLine("cd /d \"" + CmdEscape(workDir) + "\"");
            sb.AppendLine("echo Claude Code - profile " + name + "   (config: " + CmdEscape(useDefault ? "default ~\\.claude" : cfgDir) + ")");
            sb.AppendLine("call \"" + CmdEscape(claude) + "\"" + (string.IsNullOrEmpty(claudeArgs) ? "" : " " + claudeArgs));
            File.WriteAllText(script, sb.ToString(), Encoding.Default);

            string wt = FindOnPath("wt.exe");
            if (wt != null)
            {
                string a = "-w new new-tab --title \"Claude Code - " + name + "\" --suppressApplicationTitle -d \"" + workDir +
                           "\" cmd.exe /k \"" + script + "\"";
                Process.Start(new ProcessStartInfo(wt, a) { UseShellExecute = false });
            }
            else
            {
                Process.Start(new ProcessStartInfo("cmd.exe", "/k \"\"" + script + "\"\"") { UseShellExecute = true, WorkingDirectory = workDir });
            }
        }

        static string CmdEscape(string s) { return s.Replace("%", "%%"); }

        static string FindOnPath(string exe)
        {
            var dirs = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';').ToList();
            dirs.Add(Path.Combine(App.LocalAppData, @"Microsoft\WindowsApps"));
            foreach (var d in dirs)
            {
                try
                {
                    if (string.IsNullOrWhiteSpace(d)) continue;
                    var p = Path.Combine(d.Trim(), exe);
                    if (File.Exists(p)) return p;
                }
                catch { }
            }
            return null;
        }
    }

    // ------------------------------------------------------------------ shortcuts
    static class Shortcuts
    {
        public static string Desktop { get { return Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory); } }
        public static string StartMenu { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs)); } }

        public static void Create(string lnkPath, string target, string args, string description)
        {
            var t = Type.GetTypeFromProgID("WScript.Shell");
            object sh = Activator.CreateInstance(t);
            object lnk = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, sh, new object[] { lnkPath });
            var lt = lnk.GetType();
            lt.InvokeMember("TargetPath", BindingFlags.SetProperty, null, lnk, new object[] { target });
            lt.InvokeMember("Arguments", BindingFlags.SetProperty, null, lnk, new object[] { args ?? "" });
            lt.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, lnk, new object[] { Path.GetDirectoryName(target) });
            lt.InvokeMember("Description", BindingFlags.SetProperty, null, lnk, new object[] { description });
            lt.InvokeMember("IconLocation", BindingFlags.SetProperty, null, lnk, new object[] { target + ",0" });
            lt.InvokeMember("Save", BindingFlags.InvokeMethod, null, lnk, null);
        }

        public static string Target(string lnkPath)
        {
            try
            {
                var t = Type.GetTypeFromProgID("WScript.Shell");
                object sh = Activator.CreateInstance(t);
                object lnk = t.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, sh, new object[] { lnkPath });
                return lnk.GetType().InvokeMember("TargetPath", BindingFlags.GetProperty, null, lnk, null) as string;
            }
            catch { return null; }
        }

        public static string ForProfile(string root, string name, bool code)
        {
            string lnk = Path.Combine(Desktop, (code ? "Claude Code - " : "Claude - ") + name + ".lnk");
            string args = "--profile \"" + name + "\"" + (code ? " --code" : "");
            Create(lnk, App.LauncherExe, args, code ? "Claude Code (terminal) - profile " + name : "Claude Desktop - profile " + name);
            return lnk;
        }

        public static void RemoveForProfile(string name)
        {
            foreach (var n in new[] { "Claude - " + name + ".lnk", "Claude Code - " + name + ".lnk" })
            {
                var p = Path.Combine(Desktop, n);
                if (File.Exists(p)) File.Delete(p);
            }
        }
    }

    // ------------------------------------------------------------------ installer
    static class Installer
    {
        public static void Install(bool announce)
        {
            Directory.CreateDirectory(App.InstallDir);
            if (!App.IsInstalledCopy)
            {
                try { File.Copy(Application.ExecutablePath, App.InstalledExe, true); }
                catch (IOException) { throw new Exception("Close the running " + App.Name + " window first, then run the installer again."); }
            }

            Shortcuts.Create(Path.Combine(Shortcuts.Desktop, App.Name + ".lnk"), App.InstalledExe, "", "Run multiple Claude profiles side by side");
            Shortcuts.Create(Path.Combine(Shortcuts.StartMenu, App.Name + ".lnk"), App.InstalledExe, "", "Run multiple Claude profiles side by side");

            using (var k = Registry.CurrentUser.CreateSubKey(App.UninstallKey))
            {
                k.SetValue("DisplayName", App.Name);
                k.SetValue("DisplayVersion", App.Version);
                k.SetValue("Publisher", "ClaudeMulti contributors");
                k.SetValue("DisplayIcon", App.InstalledExe + ",0");
                k.SetValue("InstallLocation", App.InstallDir);
                k.SetValue("UninstallString", "\"" + App.InstalledExe + "\" --uninstall");
                k.SetValue("NoModify", 1, RegistryValueKind.DWord);
                k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                k.SetValue("EstimatedSize", (int)(new FileInfo(App.InstalledExe).Length / 1024 + 1), RegistryValueKind.DWord);
                if (App.RepoUrl.Length > 0) k.SetValue("URLInfoAbout", App.RepoUrl);
            }

            var cfg = Config.Load();
            cfg.AskedInstall = true; cfg.Save();

            if (announce)
                MessageBox.Show(App.Name + " is installed.\nUse the shortcut on your Desktop or in the Start menu.", App.Name,
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        public static void Uninstall()
        {
            var cfg = Config.Load();
            var r = MessageBox.Show(
                "Uninstall " + App.Name + "?\n\nYour profiles (logins and data) are kept" +
                (string.IsNullOrEmpty(cfg.Root) ? "." : " in:\n" + cfg.Root + "\nDelete that folder yourself if you no longer need it."),
                App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (r != DialogResult.Yes) return;

            // Remove every shortcut that points at the installed exe (app + profile shortcuts).
            foreach (var folder in new[] { Shortcuts.Desktop, Shortcuts.StartMenu })
            {
                try
                {
                    foreach (var lnk in Directory.GetFiles(folder, "*.lnk"))
                    {
                        var t = Shortcuts.Target(lnk);
                        if (t != null && string.Equals(t, App.InstalledExe, StringComparison.OrdinalIgnoreCase)) File.Delete(lnk);
                    }
                }
                catch { }
            }
            try { Registry.CurrentUser.DeleteSubKeyTree(App.UninstallKey, false); } catch { }
            try { File.Delete(Path.Combine(App.DataDir, "config.ini")); Directory.Delete(App.DataDir, false); } catch { }

            // The running exe cannot delete itself: let cmd do it a moment after we exit.
            if (Directory.Exists(App.InstallDir))
            {
                Process.Start(new ProcessStartInfo("cmd.exe",
                    "/c ping 127.0.0.1 -n 3 > nul & rmdir /s /q \"" + App.InstallDir + "\"")
                { CreateNoWindow = true, UseShellExecute = false, WorkingDirectory = Path.GetTempPath() });
            }
            MessageBox.Show(App.Name + " has been uninstalled.", App.Name, MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    // ------------------------------------------------------------------ sign-in link routing
    //
    // Google sign-in opens the web browser, which returns with a claude:// link. Windows always
    // gives that link to the Claude package, i.e. the main Claude, which ignores it because it did
    // not start that sign-in. The profile that did start it never hears back.
    //
    // When Windows hands the link over it briefly starts "claude.exe -- claude://...". While a
    // profile is waiting for a browser sign-in (seen in its log), this helper watches for that
    // process, reads the link from its command line and forwards it to the waiting profile.
    static class LoginHelper
    {
        const string MutexName = "Local\\ClaudeMulti.LoginHelper";
        static readonly TimeSpan Window = TimeSpan.FromMinutes(30);   // Claude keeps the sign-in nonce 30 minutes
        static readonly Regex AuthLine = new Regex(@"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)[^\r\n]*\[Auth\] Using system browser for:", RegexOptions.Multiline);
        static readonly Regex LinkRx = new Regex("(claude://[^\"\\s]+)", RegexOptions.IgnoreCase);

        public static void EnsureRunning()
        {
            try
            {
                using (var m = new Mutex(false, MutexName))
                {
                    bool got;
                    try { got = m.WaitOne(0); } catch (AbandonedMutexException) { got = true; }
                    if (!got) return;      // already running
                    m.ReleaseMutex();
                }
                Process.Start(new ProcessStartInfo(Application.ExecutablePath, "--login-helper") { UseShellExecute = false });
            }
            catch { }
        }

        /// Time of the profile's latest browser sign-in start, from its log (MinValue if none).
        public static DateTime PendingSince(string profileDir)
        {
            try
            {
                var log = Path.Combine(profileDir, "logs", "main.log");
                if (!File.Exists(log)) return DateTime.MinValue;
                using (var fs = new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    long take = Math.Min(fs.Length, 512 * 1024);
                    fs.Seek(-take, SeekOrigin.End);
                    var buf = new byte[take];
                    int n = fs.Read(buf, 0, (int)take);
                    var text = Encoding.UTF8.GetString(buf, 0, n);
                    var ms = AuthLine.Matches(text);
                    if (ms.Count == 0) return DateTime.MinValue;
                    DateTime t;
                    if (DateTime.TryParseExact(ms[ms.Count - 1].Groups[1].Value, "yyyy-MM-dd HH:mm:ss",
                            System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.AssumeLocal, out t))
                        return t;
                }
            }
            catch { }
            return DateTime.MinValue;
        }

        public static void Run(Config cfg)
        {
            bool created;
            var mutex = new Mutex(true, MutexName, out created);
            if (!created) return;
            var delivered = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
            HashSet<int> known = null;
            var lastActive = DateTime.Now;
            try
            {
                while (true)
                {
                    var running = Profiles.RunningDirs();
                    var live = Profiles.List(cfg.Root).Select(n => Profiles.Dir(cfg.Root, n))
                                       .Where(d => Profiles.IsRunning(running, d)).ToList();
                    if (live.Count > 0) lastActive = DateTime.Now;
                    else if (DateTime.Now - lastActive > TimeSpan.FromMinutes(2)) break;

                    // Profiles waiting for a browser sign-in that we have not answered yet.
                    var now = DateTime.Now;
                    var pending = live.Select(d => new { Dir = d, Since = PendingSince(d) })
                        .Where(p => p.Since != DateTime.MinValue && now - p.Since < Window &&
                                    (!delivered.ContainsKey(p.Dir) || delivered[p.Dir] < p.Since))
                        .OrderByDescending(p => p.Since).ToList();

                    if (pending.Count == 0)
                    {
                        known = null;
                        Thread.Sleep(2000);
                        continue;
                    }

                    // The link-carrying claude.exe lives only a moment: poll for new processes
                    // every 15 ms for ~2 s, then re-check which profiles are still waiting.
                    if (known == null) known = new HashSet<int>(Process.GetProcessesByName("claude").Select(p => p.Id));
                    string link = null;
                    var until = DateTime.Now.AddSeconds(2);
                    while (link == null && DateTime.Now < until)
                    {
                        foreach (var p in Process.GetProcessesByName("claude"))
                        {
                            if (!known.Add(p.Id)) continue;
                            var cl = NativeProc.CommandLine(p.Id);
                            if (cl == null || cl.Contains("--user-data-dir")) continue;   // ours / Claude's helpers
                            var m = LinkRx.Match(cl);
                            if (m.Success) { link = m.Groups[1].Value; break; }
                        }
                        if (link == null) Thread.Sleep(15);
                    }
                    if (link == null) continue;

                    var p0 = pending[0];
                    try
                    {
                        Launcher.StartDesktop(p0.Dir, link);
                        delivered[p0.Dir] = DateTime.Now;
                        Notify("Sign-in sent to profile '" + Path.GetFileName(p0.Dir) + "'.");
                    }
                    catch { }
                }
            }
            finally
            {
                mutex.ReleaseMutex();
            }
        }

        static void Notify(string text)
        {
            try
            {
                using (var ni = new NotifyIcon())
                {
                    ni.Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                    ni.Text = App.Name;
                    ni.Visible = true;
                    ni.ShowBalloonTip(5000, App.Name, text, ToolTipIcon.Info);
                    Thread.Sleep(6000);
                    ni.Visible = false;
                }
            }
            catch { }
        }
    }

    /// Reads another process's command line (works for very short-lived processes, unlike WMI).
    static class NativeProc
    {
        [System.Runtime.InteropServices.DllImport("ntdll.dll")]
        static extern int NtQueryInformationProcess(IntPtr h, int cls, IntPtr buf, int len, out int ret);
        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        static extern IntPtr OpenProcess(int access, bool inherit, int pid);
        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        static extern bool CloseHandle(IntPtr h);

        const int PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        const int ProcessCommandLineInformation = 60;

        public static string CommandLine(int pid)
        {
            IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return null;
            IntPtr buf = System.Runtime.InteropServices.Marshal.AllocHGlobal(65536);
            try
            {
                int ret;
                if (NtQueryInformationProcess(h, ProcessCommandLineInformation, buf, 65536, out ret) != 0) return null;
                int bytes = System.Runtime.InteropServices.Marshal.ReadInt16(buf);   // UNICODE_STRING.Length
                IntPtr str = System.Runtime.InteropServices.Marshal.ReadIntPtr(buf, IntPtr.Size == 8 ? 8 : 4);
                return System.Runtime.InteropServices.Marshal.PtrToStringUni(str, (bytes & 0xFFFF) / 2);
            }
            catch { return null; }
            finally
            {
                System.Runtime.InteropServices.Marshal.FreeHGlobal(buf);
                CloseHandle(h);
            }
        }
    }

    // ------------------------------------------------------------------ import existing Claude Code setups
    class FoundConfig
    {
        public string Name, Dir, Source;
        public int Sessions;
        public DateTime Last;
    }

    class ProjectInfo
    {
        public string Cwd;
        public int Sessions;
        public DateTime Last;
    }

    static class Importer
    {
        static string Home { get { return Environment.GetFolderPath(Environment.SpecialFolder.UserProfile); } }

        public static string Pretty(string dir)
        {
            if (dir == Launcher.DefaultConfig) return "~\\.claude (default)";
            return dir.StartsWith(Home, StringComparison.OrdinalIgnoreCase) ? "~" + dir.Substring(Home.Length) : dir;
        }

        static string Sanitize(string s)
        {
            s = Regex.Replace(s ?? "", @"[^A-Za-z0-9 _\-]", "").Trim(' ', '-', '_');
            return Profiles.IsValidName(s) ? s : null;
        }

        static string NameFromFile(string file)
        {
            var n = Path.GetFileNameWithoutExtension(file);
            n = Regex.Replace(n, @"^claude[-_ ]?", "", RegexOptions.IgnoreCase);
            return Sanitize(n);
        }

        static string NameFromDir(string dir)
        {
            if (dir == Launcher.DefaultConfig) return "main";
            var n = Path.GetFileName(dir.TrimEnd('\\')).TrimStart('.');
            n = Regex.Replace(n, @"^claude[-_ ]?", "", RegexOptions.IgnoreCase);
            return Sanitize(n) ?? "main";
        }

        static string Expand(string v)
        {
            v = v.Trim().Trim('"', '\'');
            v = Regex.Replace(v, @"\$env:(\w+)", "%$1%", RegexOptions.IgnoreCase);
            v = Regex.Replace(v, @"^(\$HOME|~)(?=[\\/]|$)", "%USERPROFILE%");
            v = Environment.ExpandEnvironmentVariables(v).Replace('/', '\\');
            try { return Path.GetFullPath(v); } catch { return v; }
        }

        static readonly Regex[] Patterns =
        {
            new Regex(@"^\s*set\s+""?CLAUDE_CONFIG_DIR=([^""\r\n]+)""?", RegexOptions.IgnoreCase | RegexOptions.Multiline),           // .bat / .cmd
            new Regex(@"\$env:CLAUDE_CONFIG_DIR\s*=\s*([""'][^""'\r\n]+[""'])", RegexOptions.IgnoreCase),                                // .ps1
            new Regex(@"^\s*(?:export\s+)?CLAUDE_CONFIG_DIR=(""[^""\r\n]+""|'[^'\r\n]+'|\S+)", RegexOptions.Multiline),                   // .sh
        };

        /// Finds Claude Code configs: launcher scripts in scanFolder (top level only),
        /// ~\.claude-* folders, and the default ~\.claude.
        public static List<FoundConfig> Detect(string scanFolder)
        {
            var found = new List<FoundConfig>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            Action<string, string, string> add = (name, dir, source) =>
            {
                if (name == null || seen.Contains(dir)) return;
                if (dir != Launcher.DefaultConfig && !Directory.Exists(dir)) return;
                seen.Add(dir);
                var st = Stats(Launcher.ProjectsDir(dir));
                found.Add(new FoundConfig { Name = name, Dir = dir, Source = source, Sessions = st.Item1, Last = st.Item2 });
            };

            if (!string.IsNullOrEmpty(scanFolder) && Directory.Exists(scanFolder))
            {
                var exts = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".bat", ".cmd", ".ps1", ".sh" };
                foreach (var f in Directory.GetFiles(scanFolder))
                {
                    try
                    {
                        if (!exts.Contains(Path.GetExtension(f)) || new FileInfo(f).Length > 65536) continue;
                        var text = File.ReadAllText(f);
                        foreach (var rx in Patterns)
                        {
                            var m = rx.Match(text);
                            if (!m.Success) continue;
                            var dir = Expand(m.Groups[1].Value);
                            add(NameFromFile(f) ?? NameFromDir(dir), dir, Path.GetFileName(f));
                            break;
                        }
                    }
                    catch { }
                }
            }

            try
            {
                foreach (var d in Directory.GetDirectories(Home, ".claude-*"))
                {
                    if (File.Exists(Path.Combine(d, ".claude.json")) || Directory.Exists(Path.Combine(d, "projects")))
                        add(NameFromDir(d), d, "user folder");
                }
            }
            catch { }

            if (Directory.Exists(Path.Combine(Home, ".claude"))) add("main", Launcher.DefaultConfig, "normal Claude Code");
            return found;
        }

        static Tuple<int, DateTime> Stats(string projectsDir)
        {
            int n = 0; var last = DateTime.MinValue;
            try
            {
                if (Directory.Exists(projectsDir))
                    foreach (var p in Directory.GetDirectories(projectsDir))
                        foreach (var f in Directory.GetFiles(p, "*.jsonl"))
                        {
                            n++;
                            var t = File.GetLastWriteTime(f);
                            if (t > last) last = t;
                        }
            }
            catch { }
            return Tuple.Create(n, last);
        }

        static readonly Regex CwdRx = new Regex("\"cwd\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"");

        static string ReadCwd(string jsonl)
        {
            try
            {
                using (var fs = new FileStream(jsonl, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var r = new StreamReader(fs))
                {
                    for (int i = 0; i < 60; i++)
                    {
                        var line = r.ReadLine();
                        if (line == null) break;
                        var m = CwdRx.Match(line);
                        if (m.Success) return Regex.Unescape(m.Groups[1].Value);
                    }
                }
            }
            catch { }
            return null;
        }

        /// Past Claude Code projects of a config, newest first.
        public static List<ProjectInfo> Projects(string configDir)
        {
            var res = new List<ProjectInfo>();
            var pd = Launcher.ProjectsDir(configDir);
            if (!Directory.Exists(pd)) return res;
            var byCwd = new Dictionary<string, ProjectInfo>(StringComparer.OrdinalIgnoreCase);
            foreach (var p in Directory.GetDirectories(pd))
            {
                var files = new DirectoryInfo(p).GetFiles("*.jsonl").OrderByDescending(f => f.LastWriteTime).ToList();
                if (files.Count == 0) continue;
                string cwd = null;
                foreach (var f in files.Take(5)) { cwd = ReadCwd(f.FullName); if (cwd != null) break; }
                if (cwd == null) continue;
                ProjectInfo pi;
                if (!byCwd.TryGetValue(cwd, out pi)) { pi = new ProjectInfo { Cwd = cwd }; byCwd[cwd] = pi; res.Add(pi); }
                pi.Sessions += files.Count;
                if (files[0].LastWriteTime > pi.Last) pi.Last = files[0].LastWriteTime;
            }
            return res.OrderByDescending(x => x.Last).ToList();
        }
    }

    class ImportForm : Form
    {
        readonly Config cfg;
        readonly ListView list = new ListView();
        readonly Label lblScan = new Label();
        public int Imported;

        public ImportForm(Config cfg)
        {
            this.cfg = cfg;
            Text = "Import existing Claude Code setups";
            Font = new Font("Segoe UI", 9.5f);
            ClientSize = new Size(760, 420);
            MinimumSize = new Size(600, 360);
            StartPosition = FormStartPosition.CenterParent;
            ShowInTaskbar = false;

            var intro = new Label
            {
                Text = "These Claude Code setups were found. Tick the ones to use as profiles. Nothing is copied: the profile links to the " +
                       "existing folder, so your login and old chats stay, and your own .bat launchers keep working. Click a name to rename it.",
                Location = new Point(12, 10), Size = new Size(736, 44), Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right
            };
            Controls.Add(intro);

            lblScan.Location = new Point(12, 64); lblScan.Size = new Size(560, 22); lblScan.AutoEllipsis = true;
            lblScan.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            Controls.Add(lblScan);
            var bScan = new Button { Text = "Scan another folder...", Location = new Point(580, 60), Size = new Size(168, 28), Anchor = AnchorStyles.Top | AnchorStyles.Right };
            Controls.Add(bScan);

            list.View = View.Details; list.CheckBoxes = true; list.FullRowSelect = true; list.LabelEdit = true;
            list.Location = new Point(12, 96); list.Size = new Size(736, 268);
            list.Anchor = AnchorStyles.Top | AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
            list.Columns.Add("Profile name", 140); list.Columns.Add("Claude Code folder", 250);
            list.Columns.Add("Chats", 60); list.Columns.Add("Last used", 120); list.Columns.Add("Found in", 140);
            Controls.Add(list);

            var bOk = new Button { Text = "Import selected", Location = new Point(510, 376), Size = new Size(140, 32), Anchor = AnchorStyles.Bottom | AnchorStyles.Right };
            var bCancel = new Button { Text = "Cancel", Location = new Point(658, 376), Size = new Size(90, 32), Anchor = AnchorStyles.Bottom | AnchorStyles.Right, DialogResult = DialogResult.Cancel };
            Controls.Add(bOk); Controls.Add(bCancel);
            AcceptButton = bOk; CancelButton = bCancel;

            bScan.Click += (s, e) =>
            {
                var p = MainForm.PickFolder("Folder with your Claude launcher scripts (.bat, .cmd, .ps1) that set CLAUDE_CONFIG_DIR.", cfg.ScanFolder);
                if (p != null) { cfg.ScanFolder = p; cfg.Save(); Fill(); }
            };
            list.AfterLabelEdit += (s, e) =>
            {
                if (e.Label != null && !Profiles.IsValidName(e.Label.Trim()))
                {
                    e.CancelEdit = true;
                    MessageBox.Show(this, "Letters, digits, space, - and _ only.", App.Name);
                }
            };
            bOk.Click += (s, e) => DoImport();
            Load += (s, e) => Fill();
        }

        void Fill()
        {
            if (string.IsNullOrEmpty(cfg.ScanFolder) || !Directory.Exists(cfg.ScanFolder))
                cfg.ScanFolder = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
            lblScan.Text = "Launcher scripts scanned in:  " + cfg.ScanFolder;
            list.BeginUpdate(); list.Items.Clear();
            foreach (var f in Importer.Detect(cfg.ScanFolder))
            {
                var it = new ListViewItem(f.Name) { Tag = f };
                it.SubItems.Add(Importer.Pretty(f.Dir));
                it.SubItems.Add(f.Sessions.ToString());
                it.SubItems.Add(f.Last == DateTime.MinValue ? "-" : f.Last.ToString("yyyy-MM-dd HH:mm"));
                it.SubItems.Add(f.Source);
                bool already = Directory.Exists(Profiles.Dir(cfg.Root, f.Name)) &&
                               string.Equals(Launcher.CodeConfigDir(Profiles.Dir(cfg.Root, f.Name)), f.Dir, StringComparison.OrdinalIgnoreCase);
                it.Checked = f.Dir != Launcher.DefaultConfig && !already;
                if (already) { it.ForeColor = Color.Gray; it.SubItems[4].Text = f.Source + " (already linked)"; }
                list.Items.Add(it);
            }
            list.EndUpdate();
        }

        void DoImport()
        {
            var chosen = list.CheckedItems.Cast<ListViewItem>().ToList();
            if (chosen.Count == 0) { MessageBox.Show(this, "Tick at least one setup.", App.Name); return; }
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var it in chosen)
            {
                var name = it.Text.Trim();
                if (!Profiles.IsValidName(name)) { MessageBox.Show(this, "Invalid profile name: " + name, App.Name); return; }
                if (!names.Add(name)) { MessageBox.Show(this, "Two rows use the name '" + name + "'. Rename one.", App.Name); return; }
            }
            foreach (var it in chosen)
            {
                var f = (FoundConfig)it.Tag;
                var dir = Profiles.Dir(cfg.Root, it.Text.Trim());
                var own = Path.Combine(dir, "claude-code");
                if (Launcher.IsLinked(dir) || Directory.Exists(own))
                {
                    var r = MessageBox.Show(this, "Profile '" + it.Text.Trim() + "' already has a Claude Code setup (" + Importer.Pretty(Launcher.CodeConfigDir(dir)) +
                        ").\n\nSwitch it to " + Importer.Pretty(f.Dir) + "? The old one is not deleted.", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                    if (r != DialogResult.Yes) continue;
                }
                Launcher.LinkCodeConfig(dir, f.Dir);
                Imported++;
            }
            DialogResult = DialogResult.OK;
            Close();
        }
    }

    class ResumeForm : Form
    {
        readonly ListView list = new ListView();
        readonly string profileDir, name;

        public ResumeForm(string profileDir, string name)
        {
            this.profileDir = profileDir; this.name = name;
            Text = "Old Claude Code chats - " + name;
            Font = new Font("Segoe UI", 9.5f);
            ClientSize = new Size(760, 440);
            MinimumSize = new Size(600, 360);
            StartPosition = FormStartPosition.CenterParent;
            ShowInTaskbar = false;

            var cfgDir = Launcher.CodeConfigDir(profileDir);
            var intro = new Label
            {
                Text = "Projects where profile '" + name + "' used Claude Code  (" + Importer.Pretty(cfgDir) + ").\n" +
                       "Pick one: Claude Code opens in that folder and lets you choose an old chat to continue.",
                Location = new Point(12, 10), Size = new Size(736, 40), Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right
            };
            Controls.Add(intro);

            list.View = View.Details; list.FullRowSelect = true; list.MultiSelect = false; list.HideSelection = false;
            list.Location = new Point(12, 56); list.Size = new Size(736, 328);
            list.Anchor = AnchorStyles.Top | AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
            list.Columns.Add("Project folder", 470); list.Columns.Add("Chats", 70); list.Columns.Add("Last used", 150);
            Controls.Add(list);

            var bResume = new Button { Text = "Pick a chat...", Location = new Point(346, 396), Size = new Size(130, 32), Anchor = AnchorStyles.Bottom | AnchorStyles.Right };
            var bCont = new Button { Text = "Continue last chat", Location = new Point(482, 396), Size = new Size(160, 32), Anchor = AnchorStyles.Bottom | AnchorStyles.Right };
            var bClose = new Button { Text = "Close", Location = new Point(648, 396), Size = new Size(100, 32), Anchor = AnchorStyles.Bottom | AnchorStyles.Right, DialogResult = DialogResult.Cancel };
            Controls.Add(bResume); Controls.Add(bCont); Controls.Add(bClose);
            CancelButton = bClose;

            bResume.Click += (s, e) => Open("--resume");
            bCont.Click += (s, e) => Open("--continue");
            list.DoubleClick += (s, e) => Open("--resume");

            foreach (var p in Importer.Projects(cfgDir))
            {
                var it = new ListViewItem(p.Cwd) { Tag = p };
                it.SubItems.Add(p.Sessions.ToString());
                it.SubItems.Add(p.Last.ToString("yyyy-MM-dd HH:mm"));
                if (!Directory.Exists(p.Cwd)) { it.ForeColor = Color.Gray; it.SubItems[0].Text = p.Cwd + "   (folder missing)"; }
                list.Items.Add(it);
            }
            if (list.Items.Count > 0) list.Items[0].Selected = true;
            else list.Items.Add(new ListViewItem("No Claude Code chats yet for this profile."));
        }

        void Open(string arg)
        {
            if (list.SelectedItems.Count == 0 || !(list.SelectedItems[0].Tag is ProjectInfo)) return;
            var p = (ProjectInfo)list.SelectedItems[0].Tag;
            try
            {
                if (!Directory.Exists(p.Cwd)) throw new Exception("This folder no longer exists:\n" + p.Cwd);
                Launcher.StartCode(profileDir, name, p.Cwd, arg);
                Close();
            }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, App.Name, MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }
    }

    // ------------------------------------------------------------------ UI
    class MainForm : Form
    {
        static readonly Color Accent = Color.FromArgb(204, 98, 64);
        static readonly Color HeaderBg = Color.FromArgb(250, 240, 232);

        readonly Config cfg;
        readonly ListView list = new ListView();
        readonly Label lblRoot = new Label();
        readonly Label lblFooter = new Label();
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        HashSet<string> running = new HashSet<string>();
        int scanning;

        public static Image Logo()
        {
            var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("ClaudeMulti.logo.png");
            return s == null ? null : Image.FromStream(s);
        }

        public static string PickFolder(string description, string start)
        {
            using (var d = new FolderBrowserDialog())
            {
                d.Description = description;
                d.ShowNewFolderButton = true;
                if (!string.IsNullOrEmpty(start) && Directory.Exists(start)) d.SelectedPath = start;
                return d.ShowDialog() == DialogResult.OK ? d.SelectedPath : null;
            }
        }

        public static bool FirstRun(Config cfg)
        {
            MessageBox.Show(
                "Welcome to " + App.Name + ".\n\nPick a folder to hold your Claude profiles. Each profile (for example Team, Perso) " +
                "gets its own sub-folder and runs as its own Claude, with its own account.",
                App.Name, MessageBoxButtons.OK, MessageBoxIcon.Information);
            string def = Path.Combine(Path.GetPathRoot(Environment.SystemDirectory), "ClaudeProfiles");
            string p = PickFolder("Choose the folder where Claude profiles will be stored (one sub-folder per profile).", def);
            if (p == null)
            {
                var r = MessageBox.Show("Use " + def + "?", App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (r != DialogResult.Yes) return false;
                p = def;
            }
            Directory.CreateDirectory(p);
            cfg.Root = p; cfg.Save();
            return true;
        }

        public MainForm(Config cfg)
        {
            this.cfg = cfg;
            Text = App.Name + " - Claude profiles";
            Font = new Font("Segoe UI", 9.5f);
            ClientSize = new Size(860, 650);
            MinimumSize = new Size(760, 640);
            StartPosition = FormStartPosition.CenterScreen;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            // header
            var header = new Panel { Dock = DockStyle.Top, Height = 72, BackColor = HeaderBg };
            var pic = new PictureBox { Image = Logo(), SizeMode = PictureBoxSizeMode.Zoom, Location = new Point(16, 10), Size = new Size(52, 52) };
            var title = new Label { Text = App.Name, Font = new Font("Segoe UI Semibold", 16f), ForeColor = Accent, AutoSize = true, Location = new Point(76, 10) };
            var sub = new Label { Text = "Run several Claude Desktop and Claude Code accounts side by side", ForeColor = Color.FromArgb(110, 80, 64), AutoSize = true, Location = new Point(79, 42) };
            header.Controls.AddRange(new Control[] { pic, title, sub });
            Controls.Add(header);

            int right = ClientSize.Width - 12;
            const int bw = 170;
            int bx = right - bw;

            lblRoot.Location = new Point(12, 86); lblRoot.Size = new Size(bx - 24, 22);
            lblRoot.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right; lblRoot.AutoEllipsis = true;
            Controls.Add(lblRoot);

            var btnRoot = new Button { Text = "Change folder...", Location = new Point(bx, 82), Size = new Size(bw, 28), Anchor = AnchorStyles.Top | AnchorStyles.Right };
            Controls.Add(btnRoot);

            list.View = View.Details; list.FullRowSelect = true; list.MultiSelect = false; list.HideSelection = false;
            list.Location = new Point(12, 118); list.Size = new Size(bx - 24, ClientSize.Height - 118 - 36);
            list.Anchor = AnchorStyles.Top | AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
            list.Columns.Add("Profile", 150); list.Columns.Add("Desktop", 80); list.Columns.Add("Claude Code", 190); list.Columns.Add("Folder", 220);
            Controls.Add(list);

            int y = 118;
            Func<string, Button> add = t =>
            {
                var b = new Button { Text = t, Location = new Point(bx, y), Size = new Size(bw, 32), Anchor = AnchorStyles.Top | AnchorStyles.Right };
                Controls.Add(b); y += 38; return b;
            };
            var bNew = add("New profile...");
            var bLaunch = add("Launch Claude");
            var bCode = add("Claude Code terminal...");
            var bResume = add("Resume old chat...");
            var bAll = add("Launch all");
            y += 8;
            var bImport = add("Import existing...");
            var bLnk = add("Desktop shortcut");
            var bCodeLnk = add("Terminal shortcut");
            var bLink = add("Paste login link...");
            var bOpen = add("Open folder");
            var bDel = add("Delete profile...");
            bLaunch.Font = new Font(Font, FontStyle.Bold);
            bLaunch.BackColor = Accent; bLaunch.ForeColor = Color.White; bLaunch.FlatStyle = FlatStyle.Flat; bLaunch.FlatAppearance.BorderSize = 0;

            lblFooter.Location = new Point(12, ClientSize.Height - 28); lblFooter.Size = new Size(ClientSize.Width - 24, 22);
            lblFooter.Anchor = AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
            lblFooter.ForeColor = Color.Gray;
            Controls.Add(lblFooter);

            btnRoot.Click += (s, e) => Safe(() =>
            {
                var p = PickFolder("Choose the folder where Claude profiles are stored.", cfg.Root);
                if (p != null) { cfg.Root = p; cfg.Save(); Reload(); }
            });
            bNew.Click += (s, e) => Safe(NewProfile);
            bLaunch.Click += (s, e) => Safe(() => { var n = Selected(); if (n != null) { Launcher.StartDesktop(Dir(n), null); ScanSoon(); } });
            list.DoubleClick += (s, e) => Safe(() => { var n = Selected(); if (n != null) { Launcher.StartDesktop(Dir(n), null); ScanSoon(); } });
            bCode.Click += (s, e) => Safe(() =>
            {
                var n = Selected(); if (n == null) return;
                var p = PickFolder("Project folder to open Claude Code in, for profile '" + n + "'.", Launcher.LastCodeDir(Dir(n)));
                if (p != null) Launcher.StartCode(Dir(n), n, p);
            });
            bAll.Click += (s, e) => Safe(() =>
            {
                foreach (var n in Profiles.List(cfg.Root)) { Launcher.StartDesktop(Dir(n), null); Thread.Sleep(500); }
                ScanSoon();
            });
            bLnk.Click += (s, e) => Safe(() =>
            {
                var n = Selected(); if (n == null) return;
                Info("Shortcut created:\n" + Shortcuts.ForProfile(cfg.Root, n, false));
            });
            bCodeLnk.Click += (s, e) => Safe(() =>
            {
                var n = Selected(); if (n == null) return;
                Info("Shortcut created:\n" + Shortcuts.ForProfile(cfg.Root, n, true) + "\n\nIt opens Claude Code in the last folder you used with this profile.");
            });
            bLink.Click += (s, e) => Safe(PasteLink);
            bImport.Click += (s, e) => Safe(() =>
            {
                using (var f = new ImportForm(cfg))
                {
                    if (f.ShowDialog(this) == DialogResult.OK) { Reload(); Info(f.Imported + " profile(s) linked to existing Claude Code setups.\n\nUse 'Resume old chat...' to open an old chat, or 'Launch Claude' to sign in to the desktop app for that profile."); }
                }
            });
            bResume.Click += (s, e) => Safe(() =>
            {
                var n = Selected(); if (n == null) return;
                using (var f = new ResumeForm(Dir(n), n)) f.ShowDialog(this);
            });
            bOpen.Click += (s, e) => Safe(() => { var n = Selected(); if (n != null) Process.Start("explorer.exe", "\"" + Dir(n) + "\""); });
            bDel.Click += (s, e) => Safe(DeleteProfile);

            timer.Interval = 4000;
            timer.Tick += (s, e) => Scan();
            Load += (s, e) => { Reload(); Scan(); timer.Start(); LoginHelper.EnsureRunning(); };
        }

        string Dir(string n) { return Profiles.Dir(cfg.Root, n); }

        void Info(string m) { MessageBox.Show(this, m, App.Name, MessageBoxButtons.OK, MessageBoxIcon.Information); }

        void Safe(Action a)
        {
            try { a(); }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, App.Name, MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        string Selected()
        {
            if (list.SelectedItems.Count == 0) { Info("Select a profile first (or create one with New profile)."); return null; }
            return list.SelectedItems[0].Text;
        }

        void Reload()
        {
            lblRoot.Text = "Profiles folder:  " + cfg.Root;
            string sel = list.SelectedItems.Count > 0 ? list.SelectedItems[0].Text : null;
            var names = Profiles.List(cfg.Root);
            list.BeginUpdate();
            list.Items.Clear();
            int nRun = 0;
            foreach (var n in names)
            {
                bool run = Profiles.IsRunning(running, Dir(n));
                if (run) nRun++;
                var it = new ListViewItem(n);
                it.SubItems.Add(run ? "Running" : "-");
                it.SubItems.Add(Launcher.IsLinked(Dir(n)) ? Importer.Pretty(Launcher.CodeConfigDir(Dir(n))) : "own");
                it.SubItems.Add(Dir(n));
                if (run) it.ForeColor = Color.ForestGreen;
                list.Items.Add(it);
                if (n == sel) it.Selected = true;
            }
            if (list.SelectedItems.Count == 0 && list.Items.Count > 0) list.Items[0].Selected = true;
            list.EndUpdate();
            lblFooter.Text = App.Name + " " + App.Version + "   -   " + names.Count + " profile(s), " + nRun + " running" +
                             (App.IsInstalledCopy ? "" : "   -   portable") +
                             "   -   Not affiliated with Anthropic.";
        }

        void ScanSoon()
        {
            var t = new System.Windows.Forms.Timer { Interval = 1500 };
            t.Tick += (s, e) => { t.Stop(); t.Dispose(); Scan(); };
            t.Start();
        }

        // WMI is slow-ish: scan on a worker thread, then refresh the list on the UI thread.
        void Scan()
        {
            if (Interlocked.Exchange(ref scanning, 1) == 1) return;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                var r = Profiles.RunningDirs();
                try
                {
                    BeginInvoke((Action)(() => { running = r; Reload(); Interlocked.Exchange(ref scanning, 0); }));
                }
                catch { Interlocked.Exchange(ref scanning, 0); }
            });
        }

        void NewProfile()
        {
            var name = Microsoft.VisualBasic.Interaction.InputBox(
                "Profile name (for example Team, Perso, Client1).\nLetters, digits, space, - and _ only.", "New profile", "");
            if (string.IsNullOrWhiteSpace(name)) return;
            name = name.Trim();
            if (!Profiles.IsValidName(name)) throw new Exception("Invalid name: '" + name + "'");
            var d = Dir(name);
            if (Directory.Exists(d)) throw new Exception("Profile '" + name + "' already exists.");
            Directory.CreateDirectory(d);
            Reload();
            foreach (ListViewItem it in list.Items) it.Selected = it.Text == name;
            var r = MessageBox.Show(this, "Profile '" + name + "' created.\n\nOpen Claude for it now and sign in with the account you want for this profile?",
                App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (r == DialogResult.Yes) { Launcher.StartDesktop(d, null); ScanSoon(); }
        }

        void PasteLink()
        {
            var n = Selected(); if (n == null) return;
            var u = Microsoft.VisualBasic.Interaction.InputBox(
                "Google sign-in links are normally sent to the right profile automatically.\n\n" +
                "If one still went to your main Claude, copy the claude:// link from the browser page and paste it here to send it to '" + n + "'.",
                "Send login link to profile", "");
            if (string.IsNullOrWhiteSpace(u)) return;
            u = u.Trim();
            if (!u.StartsWith("claude://", StringComparison.OrdinalIgnoreCase)) throw new Exception("The link must start with claude://");
            Launcher.StartDesktop(Dir(n), u);
        }

        void DeleteProfile()
        {
            var n = Selected(); if (n == null) return;
            var d = Dir(n);
            if (Profiles.IsRunning(Profiles.RunningDirs(), d)) throw new Exception("Close the '" + n + "' Claude window first.");
            var r = MessageBox.Show(this, "Delete profile '" + n + "'?\n\nIts folder (login, settings, local data) goes to the Recycle Bin.\n" + d,
                App.Name, MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
            if (r != DialogResult.Yes) return;
            Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory(d,
                Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs, Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin);
            Shortcuts.RemoveForProfile(n);
            Reload();
        }
    }
}


