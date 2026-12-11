# Builds dist\ClaudeMulti.exe with the C# compiler that ships with Windows (.NET Framework 4.x).
# No SDK or download needed.   Usage:  powershell -ExecutionPolicy Bypass -File build.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$csc  = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }

if (-not (Test-Path "$root\assets\app.ico")) { python "$root\tools\make_logo.py" }

New-Item -ItemType Directory -Force "$root\dist" | Out-Null
& $csc /nologo /target:winexe /optimize+ /platform:anycpu `
    /out:"$root\dist\ClaudeMulti.exe" `
    /win32icon:"$root\assets\app.ico" `
    /resource:"$root\assets\logo-512.png,ClaudeMulti.logo.png" `
    /reference:System.Management.dll /reference:Microsoft.VisualBasic.dll `
    /reference:System.Windows.Forms.dll /reference:System.Drawing.dll `
    "$root\src\ClaudeMulti.cs"
if ($LASTEXITCODE -ne 0) { throw "Build failed" }

$exe = Get-Item "$root\dist\ClaudeMulti.exe"
$hash = (Get-FileHash $exe -Algorithm SHA256).Hash
"$hash  ClaudeMulti.exe" | Set-Content -Encoding ascii "$root\dist\SHA256SUMS.txt"
"Built $($exe.FullName)  ($([math]::Round($exe.Length/1KB)) KB)"
"SHA256 $hash"
