# Builds dist\ae-mcp-installer.zip. The Release workflow runs this and publishes the zip.
# Needs Git, Node.js 20+ and an internet connection.
[CmdletBinding()]
param([string]$Version)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$UpstreamUrl = 'https://github.com/DaxPerera/after-effects-mcp'
# The exact upstream version we tested. To update: change it, rebuild, test in After Effects.
$UpstreamCommit = '88d5fbf08b7ae9f015ee98e5f8c4904095cf8202'
$McpbCli = '@anthropic-ai/mcpb@2.1.2'

$Root = $PSScriptRoot
$Dist = Join-Path $Root 'dist'
$Work = Join-Path $Dist 'work'
$Source = Join-Path $Work 'source'
$Bundle = Join-Path $Work 'bundle'
$Meta = Join-Path $Work 'meta.json'
$Package = Join-Path $Dist 'ae-mcp-installer'
$Zip = Join-Path $Dist 'ae-mcp-installer.zip'

function Invoke-Tool([string]$File, [string[]]$Arguments) {
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Failed (exit $LASTEXITCODE): $File $($Arguments -join ' ')" }
}
function Write-Title([string]$Text) { Write-Host "`n== $Text" -ForegroundColor Cyan }

Write-Title 'Cleaning dist'
if (Test-Path -LiteralPath $Dist) { Remove-Item -LiteralPath $Dist -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Source, (Join-Path $Bundle 'server'), $Package | Out-Null

Write-Title "Getting after-effects-mcp $($UpstreamCommit.Substring(0, 7))"
Invoke-Tool 'git' @('-C', $Source, 'init', '--quiet')
# The patch has LF line endings, so the source must keep them too
Invoke-Tool 'git' @('-C', $Source, 'config', 'core.autocrlf', 'false')
Invoke-Tool 'git' @('-C', $Source, 'fetch', '--quiet', '--depth', '1', $UpstreamUrl, $UpstreamCommit)
Invoke-Tool 'git' @('-C', $Source, 'checkout', '--quiet', $UpstreamCommit)
Invoke-Tool 'git' @('-C', $Source, 'apply', (Join-Path $Root 'patches\upstream.patch'))

Write-Title 'Building the server'
Push-Location -LiteralPath $Source
try {
    Invoke-Tool 'npm.cmd' @('ci', '--ignore-scripts', '--no-fund', '--no-audit', '--loglevel', 'error')
    # One CommonJS file with every dependency inside, so users need no node_modules
    Invoke-Tool 'node' @('node_modules/esbuild/bin/esbuild', 'src/index.ts', '--bundle', '--platform=node',
        '--target=node18', '--format=cjs', "--outfile=$(Join-Path $Bundle 'server\index.js')", "--metafile=$Meta", '--log-level=warning')
}
finally { Pop-Location }

Write-Title 'Collecting licenses'
# Of the original project and the packages that are really in server\index.js
$inputs = ([IO.File]::ReadAllText($Meta) | ConvertFrom-Json).outputs.PSObject.Properties.Value.inputs.PSObject.Properties
$packages = @($inputs | ForEach-Object { if ($_.Value.bytesInOutput -gt 0 -and $_.Name -match '^.*node_modules/(@[^/]+/)?[^/]+') { $Matches[0] } } | Sort-Object -Unique)
if ($packages.Count -eq 0) { throw 'Could not list the bundled packages.' }
$licenses = foreach ($folder in @('.') + $packages) {
    $file = Get-ChildItem -Path (Join-Path $Source "$folder\licen?e*") | Select-Object -First 1
    if (-not $file) { throw "No license file in $folder." }
    "$(if ($folder -eq '.') { "$UpstreamUrl (with changes)" } else { $folder -replace '^.*node_modules/' })`n`n$([IO.File]::ReadAllText($file.FullName).Trim())`n"
}
[IO.File]::WriteAllText((Join-Path $Bundle 'LICENSES.txt'), ($licenses -join "`n$('-' * 70)`n"))
Write-Host "  $($packages.Count) packages"

Write-Title 'Packing after-effects.mcpb'
$manifest = [IO.File]::ReadAllText((Join-Path $Root 'mcpb\manifest.json'))
# The installer only offers the extension again when the version differs
if ($Version) { $manifest = $manifest -replace '(?<="version": ")[^"]+', $Version }
[IO.File]::WriteAllText((Join-Path $Bundle 'manifest.json'), $manifest, (New-Object Text.UTF8Encoding($false)))
Invoke-Tool 'npx.cmd' @('--yes', $McpbCli, 'validate', (Join-Path $Bundle 'manifest.json'))
Invoke-Tool 'npx.cmd' @('--yes', $McpbCli, 'pack', $Bundle, (Join-Path $Package 'after-effects.mcpb'))

Write-Title 'Creating the zip'
Copy-Item -LiteralPath (Join-Path $Source 'src\scripts\mcp-bridge-auto.jsx') -Destination $Package
foreach ($f in 'install.cmd', 'ae-mcp-setup.ps1') {
    Copy-Item -LiteralPath (Join-Path $Root $f) -Destination $Package
}
Compress-Archive -Path $Package -DestinationPath $Zip -Force
Remove-Item -LiteralPath $Work -Recurse -Force

Write-Host "`nDone: $Zip ($([math]::Round((Get-Item -LiteralPath $Zip).Length / 1KB)) KB)" -ForegroundColor Green
