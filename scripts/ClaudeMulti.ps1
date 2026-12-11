<#
  ClaudeMulti - run several independent Claude Desktop instances on one PC.

  Each profile is a folder. Claude is started with --user-data-dir=<that folder>,
  so every profile has its own login, settings, MCP config and chats, and runs
  side by side with the normal Claude and with the other profiles.

  Usage:
    ClaudeMulti.ps1                      -> opens the manager window
    ClaudeMulti.ps1 -Profile Team        -> launches the "Team" profile directly
    ClaudeMulti.ps1 -Profile Team -Url "claude://..."   -> hands a login link to that profile
    ClaudeMulti.ps1 -Profile Team -Code                 -> Claude Code (terminal) for that profile
    ClaudeMulti.ps1 -Profile Team -Code -Dir C:\proj    -> ...started in C:\proj

  Claude Code gets its own account per profile through CLAUDE_CONFIG_DIR=<profile>\claude-code.
#>
param(
    [string]$Profile,
    [string]$Url,
    [switch]$Code,
    [string]$Dir
)

$ErrorActionPreference = 'Stop'
$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $ScriptDir 'config.json'

# ---------------------------------------------------------------- config
function Get-Config {
    if (Test-Path $ConfigPath) {
        try { return Get-Content $ConfigPath -Raw | ConvertFrom-Json } catch {}
    }
    return [pscustomobject]@{ root = '' }
}
function Save-Config($cfg) {
    $cfg | ConvertTo-Json | Set-Content -Encoding utf8 $ConfigPath
}

# ---------------------------------------------------------------- claude.exe
# Resolved on every launch, because the install folder changes with each update.
function Get-ClaudeExe {
    $pkg = Get-AppxPackage -Name 'Claude' -ErrorAction SilentlyContinue |
           Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
    if ($pkg) {
        foreach ($rel in 'app\claude.exe', 'claude.exe') {
            $p = Join-Path $pkg.InstallLocation $rel
            if (Test-Path $p) { return $p }
        }
    }
    # Older (non-MSIX) installer
    $legacy = Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe'
    if (Test-Path $legacy) { return $legacy }
    throw 'Claude Desktop was not found. Install it first.'
}

# ---------------------------------------------------------------- profiles
function Test-ProfileName([string]$name) {
    return $name -match '^[A-Za-z0-9][A-Za-z0-9 _\-]{0,40}$'
}
function Get-ProfileDir([string]$root, [string]$name) { Join-Path $root $name }

function Get-Profiles([string]$root) {
    if (-not $root -or -not (Test-Path $root)) { return @() }
    Get-ChildItem $root -Directory | Where-Object { Test-ProfileName $_.Name } | Sort-Object Name
}

function Get-RunningDirs {
    # user-data-dir of every running Claude main process (lower-case)
    $set = @{}
    Get-CimInstance Win32_Process -Filter "name='claude.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -notmatch '--type=' } |
        ForEach-Object {
            if ($_.CommandLine -match '--user-data-dir="?([^"]+?)"?(\s|$)') {
                $set[$Matches[1].TrimEnd('\').ToLower()] = $true
            }
        }
    return $set
}

function Start-ClaudeProfile([string]$dir, [string]$link) {
    $exe = Get-ClaudeExe
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $argList = @("--user-data-dir=`"$dir`"")
    if ($link) { $argList += "`"$link`"" }
    Start-Process -FilePath $exe -ArgumentList $argList
}

# ---------------------------------------------------------------- Claude Code (terminal)
function Get-CodeConfigDir([string]$profileDir) { Join-Path $profileDir 'claude-code' }

function Get-LastCodeDir([string]$profileDir) {
    $f = Join-Path $profileDir 'code-last-dir.txt'
    if (Test-Path $f) {
        $d = (Get-Content $f -Raw).Trim()
        if ($d -and (Test-Path $d)) { return $d }
    }
    return $env:USERPROFILE
}

function Start-ClaudeCode([string]$profileDir, [string]$name, [string]$workDir) {
    if (-not (Get-Command claude -ErrorAction SilentlyContinue)) {
        throw "Claude Code (the 'claude' command) is not installed.`nInstall it with:  npm install -g @anthropic-ai/claude-code"
    }
    if (-not $workDir) { $workDir = Get-LastCodeDir $profileDir }
    if (-not (Test-Path $workDir)) { throw "Folder not found: $workDir" }
    $workDir = (Resolve-Path $workDir).Path
    $cfgDir  = Get-CodeConfigDir $profileDir
    New-Item -ItemType Directory -Force $cfgDir | Out-Null
    Set-Content -Encoding utf8 (Join-Path $profileDir 'code-last-dir.txt') $workDir

    # The env var is set inside the new shell (Windows Terminal may reuse an
    # existing window process, which would not inherit our environment).
    $q = { param($s) "'" + $s.Replace("'", "''") + "'" }
    $ps = @"
`$env:CLAUDE_CONFIG_DIR = $(& $q $cfgDir)
`$Host.UI.RawUI.WindowTitle = $(& $q "Claude Code - $name")
Set-Location -LiteralPath $(& $q $workDir)
Write-Host "Claude Code - profile '$name'  (config: $cfgDir)" -ForegroundColor DarkYellow
claude
"@
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($ps))
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'

    if (Get-Command wt.exe -ErrorAction SilentlyContinue) {
        Start-Process wt.exe -ArgumentList @('-w', 'new', 'new-tab', '--title', "`"Claude Code - $name`"",
            '--suppressApplicationTitle', '-d', "`"$workDir`"", $psExe, '-NoLogo', '-NoExit', '-EncodedCommand', $enc)
    } else {
        Start-Process $psExe -WorkingDirectory $workDir -ArgumentList @('-NoLogo', '-NoExit', '-EncodedCommand', $enc)
    }
}

function New-ProfileShortcut([string]$root, [string]$name, [switch]$Code) {
    $dir     = Get-ProfileDir $root $name
    $desktop = [Environment]::GetFolderPath('Desktop')
    $lnkPath = Join-Path $desktop $(if ($Code) { "Claude Code - $name.lnk" } else { "Claude - $name.lnk" })
    $ico     = Join-Path $dir 'profile.ico'

    if (-not (Test-Path $ico)) {
        try {
            Add-Type -AssemblyName System.Drawing
            $icon = [System.Drawing.Icon]::ExtractAssociatedIcon((Get-ClaudeExe))
            $fs = [IO.File]::Create($ico); $icon.Save($fs); $fs.Close()
        } catch {}
    }

    $sh  = New-Object -ComObject WScript.Shell
    $lnk = $sh.CreateShortcut($lnkPath)
    $lnk.TargetPath       = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $lnk.Arguments        = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptDir\ClaudeMulti.ps1`" -Profile `"$name`"$(if ($Code) { ' -Code' })"
    $lnk.WorkingDirectory = $ScriptDir
    $lnk.WindowStyle      = 7   # minimized: no console flash
    $lnk.Description      = $(if ($Code) { "Claude Code (terminal) - profile $name" } else { "Claude Desktop - profile $name" })
    if (Test-Path $ico) { $lnk.IconLocation = "$ico,0" }
    $lnk.Save()
    return $lnkPath
}

# ---------------------------------------------------------------- direct launch mode
if ($Profile) {
    $cfg = Get-Config
    if (-not $cfg.root) { throw 'No profiles folder set yet. Run ClaudeMulti without -Profile first.' }
    if (-not (Test-ProfileName $Profile)) { throw "Invalid profile name: $Profile" }
    $pdir = Get-ProfileDir $cfg.root $Profile
    if ($Code) { Start-ClaudeCode $pdir $Profile $Dir }
    else       { Start-ClaudeProfile $pdir $Url }
    return
}

# ---------------------------------------------------------------- GUI
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

$cfg = Get-Config

function Select-Root($current) {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Choose the folder where Claude profiles will be stored (one sub-folder per instance).'
    $dlg.ShowNewFolderButton = $true
    if ($current -and (Test-Path $current)) { $dlg.SelectedPath = $current }
    elseif (Test-Path 'C:\ClaudeProfiles') { $dlg.SelectedPath = 'C:\ClaudeProfiles' }
    if ($dlg.ShowDialog() -eq 'OK') { return $dlg.SelectedPath }
    return $null
}

if (-not $cfg.root) {
    [System.Windows.Forms.MessageBox]::Show(
        "Welcome to ClaudeMulti.`n`nPick a folder to hold your Claude profiles. Each profile (e.g. Team, Perso) gets its own sub-folder and runs as its own Claude window.",
        'ClaudeMulti', 'OK', 'Information') | Out-Null
    $picked = Select-Root $null
    if (-not $picked) {
        $picked = 'C:\ClaudeProfiles'
        New-Item -ItemType Directory -Force $picked | Out-Null
    }
    $cfg.root = $picked; Save-Config $cfg
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'ClaudeMulti - Claude Desktop instances'
$form.Size = New-Object System.Drawing.Size(740, 520)
$form.MinimumSize = $form.Size
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon((Get-ClaudeExe)) } catch {}

$lblRoot = New-Object System.Windows.Forms.Label
$lblRoot.Location = '12,12'; $lblRoot.Size = '546,22'; $lblRoot.Anchor = 'Top,Left,Right'
$lblRoot.AutoEllipsis = $true
$form.Controls.Add($lblRoot)

$btnRoot = New-Object System.Windows.Forms.Button
$btnRoot.Text = 'Change folder...'; $btnRoot.Location = '566,8'; $btnRoot.Size = '150,28'; $btnRoot.Anchor = 'Top,Right'
$form.Controls.Add($btnRoot)

$list = New-Object System.Windows.Forms.ListView
$list.View = 'Details'; $list.FullRowSelect = $true; $list.MultiSelect = $false; $list.HideSelection = $false
$list.Location = '12,44'; $list.Size = '546,420'; $list.Anchor = 'Top,Bottom,Left,Right'
[void]$list.Columns.Add('Profile', 160)
[void]$list.Columns.Add('Status', 90)
[void]$list.Columns.Add('Folder', 280)
$form.Controls.Add($list)

$y = 44
function Add-Btn($text) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.Location = "566,$script:y"; $b.Size = '150,32'; $b.Anchor = 'Top,Right'
    $form.Controls.Add($b); $script:y += 38
    return $b
}
$btnNew      = Add-Btn 'New profile...'
$btnLaunch   = Add-Btn 'Launch'
$btnAll      = Add-Btn 'Launch all'
$btnCode     = Add-Btn 'Claude Code terminal...'
$btnLink     = Add-Btn 'Paste login link...'
$btnShortcut = Add-Btn 'Desktop shortcut'
$btnCodeLnk  = Add-Btn 'Terminal shortcut'
$btnOpen     = Add-Btn 'Open folder'
$btnDelete   = Add-Btn 'Delete profile...'
$btnRefresh  = Add-Btn 'Refresh'
$btnLaunch.Font = New-Object System.Drawing.Font($form.Font, [System.Drawing.FontStyle]::Bold)

function Update-List {
    $lblRoot.Text = "Profiles folder:  $($cfg.root)"
    $sel = if ($list.SelectedItems.Count) { $list.SelectedItems[0].Text } else { $null }
    $running = Get-RunningDirs
    $list.BeginUpdate(); $list.Items.Clear()
    foreach ($p in Get-Profiles $cfg.root) {
        $it = New-Object System.Windows.Forms.ListViewItem($p.Name)
        $isRun = $running.ContainsKey($p.FullName.TrimEnd('\').ToLower())
        [void]$it.SubItems.Add($(if ($isRun) { 'Running' } else { 'Stopped' }))
        [void]$it.SubItems.Add($p.FullName)
        if ($isRun) { $it.ForeColor = [System.Drawing.Color]::ForestGreen }
        [void]$list.Items.Add($it)
        if ($p.Name -eq $sel) { $it.Selected = $true }
    }
    if (-not $list.SelectedItems.Count -and $list.Items.Count) { $list.Items[0].Selected = $true }
    $list.EndUpdate()
}

function Get-Selected {
    if (-not $list.SelectedItems.Count) {
        [System.Windows.Forms.MessageBox]::Show('Select a profile first.', 'ClaudeMulti') | Out-Null
        return $null
    }
    return $list.SelectedItems[0].Text
}

function Invoke-Safe([scriptblock]$sb) {
    try { & $sb } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'ClaudeMulti', 'OK', 'Error') | Out-Null
    }
}

$btnRoot.Add_Click({ Invoke-Safe {
    $p = Select-Root $cfg.root
    if ($p) { $cfg.root = $p; Save-Config $cfg; Update-List }
}})

$btnNew.Add_Click({ Invoke-Safe {
    $name = [Microsoft.VisualBasic.Interaction]::InputBox(
        "Profile name (e.g. Team, Perso, Client1).`nLetters, digits, space, - and _ only.", 'New profile', '')
    if (-not $name) { return }
    $name = $name.Trim()
    if (-not (Test-ProfileName $name)) { throw "Invalid name: '$name'" }
    $dir = Get-ProfileDir $cfg.root $name
    if (Test-Path $dir) { throw "Profile '$name' already exists." }
    New-Item -ItemType Directory -Force $dir | Out-Null
    $r = [System.Windows.Forms.MessageBox]::Show(
        "Profile '$name' created.`n`nLaunch it now and sign in with the account you want for it?",
        'ClaudeMulti', 'YesNo', 'Question')
    if ($r -eq 'Yes') { Start-ClaudeProfile $dir $null }
    Update-List
}})

$launchSel = { Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    Start-ClaudeProfile (Get-ProfileDir $cfg.root $n) $null
    Start-Sleep -Milliseconds 800; Update-List
}}
$btnLaunch.Add_Click($launchSel)
$list.Add_DoubleClick($launchSel)

$btnAll.Add_Click({ Invoke-Safe {
    foreach ($p in Get-Profiles $cfg.root) { Start-ClaudeProfile $p.FullName $null; Start-Sleep -Milliseconds 600 }
    Update-List
}})

$btnLink.Add_Click({ Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    $u = [Microsoft.VisualBasic.Interaction]::InputBox(
        "If you signed in through your web browser and it tried to open Claude with a 'claude://' link, " +
        "that link went to your main Claude instead of this profile.`n`n" +
        "Copy that claude:// link from the browser and paste it here to send it to '$n'.",
        'Send login link to profile', '')
    if (-not $u) { return }
    $u = $u.Trim()
    if ($u -notmatch '^claude://') { throw 'The link must start with claude://' }
    Start-ClaudeProfile (Get-ProfileDir $cfg.root $n) $u
}})

$btnShortcut.Add_Click({ Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    $lnk = New-ProfileShortcut $cfg.root $n
    [System.Windows.Forms.MessageBox]::Show("Shortcut created:`n$lnk", 'ClaudeMulti') | Out-Null
}})

$btnCode.Add_Click({ Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    $pdir = Get-ProfileDir $cfg.root $n
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Folder (project) to open Claude Code in, for profile '$n'"
    $dlg.ShowNewFolderButton = $true
    $dlg.SelectedPath = Get-LastCodeDir $pdir
    if ($dlg.ShowDialog() -ne 'OK') { return }
    Start-ClaudeCode $pdir $n $dlg.SelectedPath
}})

$btnCodeLnk.Add_Click({ Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    $lnk = New-ProfileShortcut $cfg.root $n -Code
    [System.Windows.Forms.MessageBox]::Show("Shortcut created:`n$lnk`n`nIt opens Claude Code in the last folder you used with this profile.", 'ClaudeMulti') | Out-Null
}})

$btnOpen.Add_Click({ Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    Start-Process explorer.exe (Get-ProfileDir $cfg.root $n)
}})

$btnDelete.Add_Click({ Invoke-Safe {
    $n = Get-Selected; if (-not $n) { return }
    $dir = Get-ProfileDir $cfg.root $n
    if ((Get-RunningDirs).ContainsKey($dir.TrimEnd('\').ToLower())) { throw "Close the '$n' Claude window first." }
    $r = [System.Windows.Forms.MessageBox]::Show(
        "Delete profile '$n'?`n`nIts folder (login, settings, local data) goes to the Recycle Bin.`n$dir",
        'ClaudeMulti', 'YesNo', 'Warning')
    if ($r -ne 'Yes') { return }
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($dir, 'OnlyErrorDialogs', 'SendToRecycleBin')
    foreach ($ln in "Claude - $n.lnk", "Claude Code - $n.lnk") {
        $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) $ln
        if (Test-Path $lnk) { Remove-Item $lnk }
    }
    Update-List
}})

$btnRefresh.Add_Click({ Update-List })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 5000
$timer.Add_Tick({ Update-List })
$timer.Start()

Update-List
[void]$form.ShowDialog()
$timer.Stop()


