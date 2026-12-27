[CmdletBinding()]
param([switch]$Doctor)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$MinAEYear = 2022
$TotalSteps = 7
$BridgeName = 'mcp-bridge-auto.jsx'
$PrefKey = 'Pref_SCRIPTING_FILE_NETWORK_SECURITY'
$ExtensionName = 'after-effects-mcp'
$ClaudeDownloadUrl = 'https://claude.ai/download'
$ReleasesUrl = 'https://github.com/wizley9999/ae-mcp-installer/releases'
$ProgramFilesDir = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$BridgeSource = Join-Path $PSScriptRoot $BridgeName
$ExtensionFile = Join-Path $PSScriptRoot 'after-effects.mcpb'
# Must match getAETempDir() in the server and getBridgeFolder() in the panel (patches\upstream.patch)
$BridgeDir = Join-Path $env:USERPROFILE '.ae-mcp-bridge'

# ---------------------------------------------------------------- output and input

function Step([int]$n, [string]$m) { Write-Host "`n[$n/$TotalSteps] $m" -ForegroundColor Cyan }
function Ok($m) { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Bad($m) { Write-Host "  [X]  $m" -ForegroundColor Red }
function Info($m) { Write-Host "       $m" -ForegroundColor Gray }
function Ask($m) { Write-Host "  >>   $m" -ForegroundColor White }

# Returns the position of the chosen item. The first one is chosen at the start.
function Read-Menu([string[]]$Items) {
    $current = 0
    while ($true) {
        for ($i = 0; $i -lt $Items.Count; $i++) {
            if ($i -eq $current) { Write-Host "       > $($Items[$i]) " -ForegroundColor Black -BackgroundColor White }
            else { Write-Host "         $($Items[$i]) " }
        }
        switch ([string][Console]::ReadKey($true).Key) {
            'UpArrow' { $current = ($current + $Items.Count - 1) % $Items.Count }
            'DownArrow' { $current = ($current + 1) % $Items.Count }
            'Enter' { return $current }
            'Spacebar' { return $current }
        }
        # Draw over the previous list
        [Console]::SetCursorPosition(0, [Console]::CursorTop - $Items.Count)
    }
}

# Whether a key was pressed since the last call
function Test-KeyPressed {
    $pressed = [Console]::KeyAvailable
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
    return $pressed
}

# ---------------------------------------------------------------- files and elevation

function Quote([string]$s) { "'" + $s.Replace("'", "''") + "'" }

function Invoke-Elevated([string]$Script) {
    $log = Join-Path $env:TEMP "ae-mcp-elevated-$PID.log"
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    $wrapped = "`$ErrorActionPreference = 'Stop'`ntry {`n$Script`n}`ncatch { `$_ | Out-String | Set-Content -LiteralPath $(Quote $log); exit 1 }"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrapped))
    $p = Start-Process 'powershell.exe' -Verb RunAs -Wait -PassThru -WindowStyle Hidden `
        -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc
    if ($p.ExitCode -ne 0) {
        $detail = ''
        if (Test-Path -LiteralPath $log) {
            $detail = ([string](Get-Content -LiteralPath $log -Raw)).Trim()
            Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
        }
        throw "The administrator step failed (exit $($p.ExitCode)). $detail"
    }
}

function Read-TextFile([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $encoding = New-Object Text.UTF8Encoding($false)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $encoding = New-Object Text.UTF8Encoding($true) }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $encoding = [Text.Encoding]::Unicode }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $encoding = [Text.Encoding]::BigEndianUnicode }
    else {
        # Preferences can hold bytes that are not valid UTF-8. Latin-1 writes every byte back unchanged.
        try { [void](New-Object Text.UTF8Encoding($false, $true)).GetString($bytes) }
        catch { $encoding = [Text.Encoding]::GetEncoding(28591) }
    }
    [pscustomobject]@{ Text = [IO.File]::ReadAllText($Path, $encoding); Encoding = $encoding }
}

# ---------------------------------------------------------------- After Effects

# Only versions that were opened before: the others have no settings to allow scripts in
function Get-AEInstalls {
    $dirs = @()
    $root = Join-Path $ProgramFilesDir 'Adobe'
    if (Test-Path -LiteralPath $root) {
        $dirs += Get-ChildItem -LiteralPath $root -Directory -Filter 'Adobe After Effects *' -ErrorAction SilentlyContinue | ForEach-Object FullName
    }
    # Installs on another drive
    Get-ChildItem 'HKLM:\SOFTWARE\Adobe\After Effects' -ErrorAction SilentlyContinue | ForEach-Object {
        $path = [string]$_.GetValue('InstallPath')
        if ($path) { $dirs += Split-Path $path.TrimEnd('\') -Parent }
    }
    @($dirs | Where-Object { $_ } | Sort-Object -Unique | ForEach-Object {
            if ((Split-Path $_ -Leaf) -notmatch '^Adobe After Effects (\d{4})$') { return }
            $year = [int]$Matches[1]
            $exe = Join-Path $_ 'Support Files\AfterFX.exe'
            if ($year -lt $MinAEYear -or -not (Test-Path -LiteralPath $exe)) { return }
            [pscustomobject]@{
                Year   = $year
                Name   = "After Effects $year"
                Exe    = $exe
                Panels = Join-Path $_ 'Support Files\Scripts\ScriptUI Panels'
            }
        } | Where-Object { Get-PrefFolder $_ } | Sort-Object Year -Descending)
}

function Get-AEProcesses { @(Get-Process -Name 'AfterFX' -ErrorAction SilentlyContinue) }

# After Effects keeps its settings in a folder per update, such as 26.3 and 26.5 for 2026. It creates
# the folder the first time it opens and leaves the older ones behind, so the highest one is in use.
function Get-PrefFolder($Ae) {
    Get-ChildItem -LiteralPath (Join-Path $env:APPDATA 'Adobe\After Effects') -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match "^$($Ae.Year - 2000)\.\d+$" } |
        Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
}

# Found by content, because the file name depends on the language of After Effects
function Get-PrefFiles($Ae) {
    $folder = Get-PrefFolder $Ae
    if (-not $folder) { return }
    Get-ChildItem -LiteralPath $folder.FullName -Recurse -File -Filter '*.txt' -ErrorAction SilentlyContinue |
        Where-Object { Select-String -LiteralPath $_.FullName -SimpleMatch "`"$PrefKey`"" -Quiet }
}

function Test-PrefEnabled([string]$Text) { $Text -match "`"$PrefKey`"\s*=\s*(`"0*1`"|0*1\b)" }

function Test-ScriptingAllowed($Ae) {
    $files = @(Get-PrefFiles $Ae)
    $files.Count -gt 0 -and @($files | Where-Object { -not (Test-PrefEnabled (Read-TextFile $_.FullName).Text) }).Count -eq 0
}

function Test-PanelInstalled($Ae) {
    $panel = Join-Path $Ae.Panels $BridgeName
    if (-not (Test-Path -LiteralPath $panel)) { return $false }
    if (-not (Test-Path -LiteralPath $BridgeSource)) { return $true }
    (Get-FileHash -LiteralPath $panel).Hash -eq (Get-FileHash -LiteralPath $BridgeSource).Hash
}

# ---------------------------------------------------------------- Claude Desktop

# The exe that also accepts a file to open. Double-clicking a .mcpb does nothing in the
# current build, because it does not register the file type. The Microsoft Store version is
# not supported: its exe and its folders have other names.
function Get-ClaudeLauncher {
    # The older build comes second: it can still be there after moving to the new one
    foreach ($p in 'Microsoft\WindowsApps\claude-desktop.exe', 'AnthropicClaude\claude.exe') {
        $exe = Join-Path $env:LOCALAPPDATA $p
        if (Test-Path -LiteralPath $exe) { return $exe }
    }
    return $null
}

function Get-BundledVersion {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($ExtensionFile)
    try {
        $reader = New-Object IO.StreamReader($zip.GetEntry('manifest.json').Open())
        try { ($reader.ReadToEnd() | ConvertFrom-Json).version } finally { $reader.Dispose() }
    }
    finally { $zip.Dispose() }
}

# Usually one version, but a removed Claude can leave its folder behind
function Get-InstalledExtensionVersions {
    # Claude keeps its data in the first folder now. Older versions use the others.
    foreach ($dir in "$env:LOCALAPPDATA\Claude-Data\claude_*", "$env:LOCALAPPDATA\Packages\Claude_*\LocalCache\Roaming\Claude", "$env:APPDATA\Claude") {
        foreach ($m in Get-ChildItem -Path "$dir\Claude Extensions\*\manifest.json" -ErrorAction SilentlyContinue) {
            try {
                $manifest = [IO.File]::ReadAllText($m.FullName) | ConvertFrom-Json
                if ($manifest.name -eq $ExtensionName) { [string]$manifest.version }
            }
            catch {} # still being written, or not ours
        }
    }
}

# ---------------------------------------------------------------- steps

function Assert-Programs {
    Step 1 'Checking your programs'
    if (-not (Test-Path -LiteralPath $BridgeSource) -or -not (Test-Path -LiteralPath $ExtensionFile)) {
        throw "Some installer files are missing. Download ae-mcp-installer.zip from $ReleasesUrl, extract all of it and run install.cmd again."
    }
    $aes = @(Get-AEInstalls)
    if ($aes.Count -eq 0) {
        throw "After Effects $MinAEYear or later was not found. Install it and open it once, then run install.cmd again."
    }
    Ok (($aes | ForEach-Object Name) -join ', ')

    if (-not (Get-ClaudeLauncher)) {
        throw "Claude Desktop is not installed. Install it from $ClaudeDownloadUrl, then run install.cmd again."
    }
    Ok 'Claude Desktop'
    return $aes
}

function Select-AE($Installs) {
    Step 2 'Choosing your After Effects'
    Ask 'Choose with the up and down arrow keys, then press Enter.'
    $choice = $Installs[(Read-Menu $Installs.Name)]
    Ok $choice.Name
    return $choice
}

function Wait-AEClosed {
    Step 3 'Closing After Effects'
    if (@(Get-AEProcesses).Count -gt 0) {
        Ask 'Save your work and close After Effects. This continues by itself.'
        while (@(Get-AEProcesses).Count -gt 0) { Start-Sleep -Milliseconds 500 }
        Start-Sleep -Seconds 2 # it writes its preferences while closing
    }
    Ok 'After Effects is closed.'
}

function Install-Panel($Ae) {
    Step 4 'Adding the panel to After Effects'
    if (-not (Test-PanelInstalled $Ae)) {
        # Normally Program Files needs administrator rights; skip the prompt when it is not needed
        try {
            New-Item -ItemType Directory -Force -Path $Ae.Panels | Out-Null
            Copy-Item -Force -LiteralPath $BridgeSource -Destination $Ae.Panels
        }
        catch { Copy-PanelElevated $Ae }
        if (-not (Test-PanelInstalled $Ae)) { throw "$($Ae.Name): could not add the panel." }
    }
    Ok $Ae.Name
}

function Copy-PanelElevated($Ae) {
    $script = "New-Item -ItemType Directory -Force -Path $(Quote $Ae.Panels) | Out-Null`n" +
        "Copy-Item -Force -LiteralPath $(Quote $BridgeSource) -Destination $(Quote $Ae.Panels)"
    while ($true) {
        Ask 'When Windows asks for permission, click [Yes].'
        try { Invoke-Elevated $script; return }
        catch [InvalidOperationException] {
            # The prompt was declined
            Warn 'Without permission the panel cannot be added to the After Effects folder.'
            Ask 'Press Enter to try again, or close this window to stop.'
            [void](Read-Host)
        }
    }
}

function Enable-Scripting($Ae) {
    Step 5 'Allowing scripts'
    foreach ($f in @(Get-PrefFiles $Ae)) {
        $file = Read-TextFile $f.FullName
        if (Test-PrefEnabled $file.Text) { continue }
        $new = [regex]::Replace($file.Text, "(`"$PrefKey`"\s*=\s*)`"\d+`"", '${1}"1"')
        $new = [regex]::Replace($new, "(`"$PrefKey`"\s*=\s*)\d+", '${1}01')
        if (-not (Test-Path -LiteralPath "$($f.FullName).bak")) { Copy-Item -LiteralPath $f.FullName -Destination "$($f.FullName).bak" }
        [IO.File]::WriteAllText($f.FullName, $new, $file.Encoding)
    }
    if (Test-ScriptingAllowed $Ae) { Ok $Ae.Name; return }
    Warn 'Could not do this automatically. When After Effects opens in step 7:'
    Info '1. Open Edit > Preferences > Scripting & Expressions.'
    Info "2. Check 'Allow Scripts to Write Files and Access Network' and click OK."
}

function Open-Extension { Start-Process -FilePath (Get-ClaudeLauncher) -ArgumentList "`"$ExtensionFile`"" }

function Connect-Claude {
    Step 6 'Adding After Effects to Claude'
    $version = Get-BundledVersion
    if ($version -in @(Get-InstalledExtensionVersions)) { Ok 'Already added.'; return }

    [void](Test-KeyPressed) # forget earlier key presses
    Open-Extension
    Ask 'When Claude shows an install window, click [Install]. This continues by itself.'
    # Claude started by this shows the window after signing in. Claude that was already running loses it.
    Info 'If Claude asks you to sign in, do that first.'
    Info 'If no install window appears after that, press any key here to open it again.'
    while ($version -notin @(Get-InstalledExtensionVersions)) {
        if (Test-KeyPressed) { Info 'Opening it again...'; Open-Extension }
        Start-Sleep -Milliseconds 500
    }
    Ok 'Added.'
}

function Confirm-Connection($Ae) {
    Step 7 'Checking the connection'
    $resultFile = Join-Path $BridgeDir 'ae_mcp_result.json'
    New-Item -ItemType Directory -Force -Path $BridgeDir | Out-Null
    Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue
    $id = [guid]::NewGuid().ToString()
    $command = [ordered]@{ command = 'getProjectInfo'; args = @{}; requestId = $id; timestamp = [datetime]::UtcNow.ToString('o'); status = 'pending' }
    [IO.File]::WriteAllText((Join-Path $BridgeDir 'ae_command.json'), (ConvertTo-Json $command), (New-Object Text.UTF8Encoding($false)))

    if (@(Get-AEProcesses).Count -eq 0) {
        Info "Opening $($Ae.Name)..."
        Start-Process -FilePath $Ae.Exe
    }
    Ask "In the After Effects menu, click Window > $BridgeName. This continues by itself."
    while ($true) {
        # The answer to this very command proves that the panel is running and may write files
        try { if (([IO.File]::ReadAllText($resultFile) | ConvertFrom-Json)._requestId -eq $id) { break } } catch {}
        Start-Sleep -Milliseconds 500
    }
    Ok 'After Effects answered.'
}

function Show-VersionStatus($Ae) {
    if (-not (Test-PanelInstalled $Ae)) { Info "$($Ae.Name): not set up. To use it, run install.cmd again and choose it."; return $false }
    if (-not (Test-ScriptingAllowed $Ae)) { Warn "$($Ae.Name): scripts are not allowed yet. Close After Effects and run install.cmd again."; return $false }
    Ok "$($Ae.Name): ready"
    return $true
}

function Invoke-Doctor {
    Write-Host "`nHealth check (changes nothing)" -ForegroundColor Cyan
    $aes = @(Get-AEInstalls)
    if ($aes.Count -eq 0) { Bad "After Effects $MinAEYear or later was not found." }
    $healthy = @($aes | Where-Object { Show-VersionStatus $_ }).Count -gt 0

    if (Get-ClaudeLauncher) { Ok 'Claude Desktop' }
    else { Bad 'Claude Desktop is not installed.'; $healthy = $false }
    $versions = @(Get-InstalledExtensionVersions)
    if ($versions.Count -gt 0) { Ok "After Effects is added to Claude. ($($versions -join ', '))" }
    else { Bad 'After Effects is not added to Claude.'; $healthy = $false }
    return $healthy
}

function Invoke-Setup {
    $aes = @(Assert-Programs)
    $selected = Select-AE $aes
    Wait-AEClosed
    Install-Panel $selected
    Enable-Scripting $selected
    Connect-Claude
    Confirm-Connection $selected

    Write-Host "`n$('=' * 60)"
    Write-Host " All done!`n" -ForegroundColor Green
    foreach ($ae in $aes) {
        # The selected version just proved that it works, even if its settings are only saved on exit
        if ($ae -eq $selected) { Ok "$($ae.Name): ready" } else { [void](Show-VersionStatus $ae) }
    }
    Write-Host ''
    Info "Keep the Window > $BridgeName panel open in After Effects and try this in Claude:"
    Write-Host '       "Create a 1920x1080 30fps composition with a text layer that says Hello"' -ForegroundColor White
    Write-Host ('=' * 60)
}

try {
    Write-Host "`n  After Effects MCP for Claude Desktop" -ForegroundColor Magenta
    if (-not $Doctor) { Invoke-Setup }
    elseif (-not (Invoke-Doctor)) { exit 1 }
    exit 0
}
catch {
    Write-Host ''
    Bad $_.Exception.Message
    Write-Host "  Setup stopped. Fix the problem and run install.cmd again. It is safe to run more than once." -ForegroundColor Yellow
    exit 1
}
