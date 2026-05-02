# Sprint 3.2 lifecycle regression - install/uninstall/install cycles.
# Verifies that uninstall is clean, re-installable, and idempotent.
# ASCII-only per LESSONS_LEARNED.md.
#
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File install-uninstall-cycles.ps1 `
#       -WorkspaceRoot "C:\path\to\your\cowork\project" `
#       -PluginRoot   "C:\path\to\cowork-bridge-windows"
#
# Both paths are required. WorkspaceRoot is the Cowork project to install the
# bridge into. PluginRoot is the location of the plugin source (typically
# Cowork's plugin cache, or wherever you've cloned the repo for development).
# The task name is computed automatically from WorkspaceRoot using the same
# MD5-prefix algorithm as setup-bridge.ps1.
#
# Takes ~30 seconds end-to-end.

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$WorkspaceRoot,
    [Parameter(Mandatory=$true)][string]$PluginRoot
)

$ErrorActionPreference = "Continue"

$setup       = Join-Path $PluginRoot "skills\windows-bridge\scripts\setup-bridge.ps1"
$uninstall   = Join-Path $PluginRoot "skills\windows-bridge\scripts\uninstall-bridge.ps1"
$watcherSrc  = Join-Path $PluginRoot "skills\windows-bridge\scripts\watcher.ps1"
$watcherDest = Join-Path $WorkspaceRoot "automation\bridge\watcher.ps1"

# Compute task name (matches setup-bridge.ps1's default algorithm).
$md5  = [System.Security.Cryptography.MD5]::Create()
$bytes = [System.Text.Encoding]::UTF8.GetBytes($WorkspaceRoot.ToLower())
$hash = [System.BitConverter]::ToString($md5.ComputeHash($bytes)).Replace('-','').Substring(0,8).ToLower()
$taskName = "CoworkBridge-$hash"

$allPass = $true

function Ensure-WatcherInPlace {
    if (-not (Test-Path $watcherDest)) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $watcherDest) | Out-Null
        Copy-Item $watcherSrc $watcherDest -Force
        Write-Host "  (restored watcher.ps1 - was removed by purge)"
    }
}

function Check-TaskState {
    param([string]$Expected)
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) { $actual = "registered" } else { $actual = "unregistered" }
    if ($actual -eq $Expected) {
        Write-Host "  PASS: task is $actual"
        return $true
    } else {
        Write-Warning "  FAIL: task is $actual, expected $Expected"
        return $false
    }
}

Write-Host "===== Lifecycle regression ====="
Write-Host ("  WorkspaceRoot: " + $WorkspaceRoot)
Write-Host ("  PluginRoot:    " + $PluginRoot)
Write-Host ("  TaskName:      " + $taskName)

# CYCLE 1: uninstall (no purge), reinstall
Write-Host ""
Write-Host "Cycle 1: uninstall (no purge), reinstall"
Write-Host "--- uninstall ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $WorkspaceRoot
$allPass = (Check-TaskState "unregistered") -and $allPass
Write-Host "--- reinstall (-SkipRoundTrip) ---"
Ensure-WatcherInPlace
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -WorkspaceRoot $WorkspaceRoot -SkipRoundTrip
Start-Sleep -Seconds 1
$allPass = (Check-TaskState "registered") -and $allPass

# CYCLE 2: uninstall with -PurgeData, reinstall
Write-Host ""
Write-Host "Cycle 2: uninstall -PurgeData, reinstall"
Write-Host "--- uninstall -PurgeData ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $WorkspaceRoot -PurgeData
$allPass = (Check-TaskState "unregistered") -and $allPass
if (Test-Path (Join-Path $WorkspaceRoot "automation")) {
    Write-Warning "  FAIL: automation/ still exists after -PurgeData"
    $allPass = $false
} else {
    Write-Host "  PASS: automation/ tree removed"
}
Write-Host "--- reinstall (-SkipRoundTrip) ---"
Ensure-WatcherInPlace
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -WorkspaceRoot $WorkspaceRoot -SkipRoundTrip
Start-Sleep -Seconds 1
$allPass = (Check-TaskState "registered") -and $allPass

# CYCLE 3: uninstall, uninstall again (idempotency), reinstall
Write-Host ""
Write-Host "Cycle 3: uninstall, uninstall again (idempotency check), reinstall"
Write-Host "--- uninstall ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $WorkspaceRoot
$allPass = (Check-TaskState "unregistered") -and $allPass
Write-Host "--- uninstall again (should be no-op) ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $WorkspaceRoot
$allPass = (Check-TaskState "unregistered") -and $allPass
Write-Host "--- reinstall (full round-trip this time) ---"
Ensure-WatcherInPlace
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -WorkspaceRoot $WorkspaceRoot
Start-Sleep -Seconds 1
$allPass = (Check-TaskState "registered") -and $allPass

# SUMMARY
Write-Host ""
Write-Host "===== Regression result ====="
if ($allPass) {
    Write-Host "ALL PASS"
} else {
    Write-Host "SOME FAILED - see warnings above"
}
