# Sprint 3.2 lifecycle regression - install/uninstall/install cycles
# Verifies that uninstall is clean, re-installable, and idempotent.
# Run from any PowerShell window. Takes ~30 seconds.
# ASCII-only per LESSONS_LEARNED.md.

$ErrorActionPreference = "Continue"

$ws = "C:\Users\mattm\OneDrive\Documents\Claude\Projects\Bridge Skill Build"
$plugin = "$ws\cowork-bridge-windows"
$setup = "$plugin\skills\windows-bridge\scripts\setup-bridge.ps1"
$uninstall = "$plugin\skills\windows-bridge\scripts\uninstall-bridge.ps1"
$watcherSrc = "$plugin\skills\windows-bridge\scripts\watcher.ps1"
$watcherDest = "$ws\automation\bridge\watcher.ps1"
$taskName = "CoworkBridge-af9af51f"

$allPass = $true

function Ensure-WatcherInPlace {
    if (-not (Test-Path $watcherDest)) {
        New-Item -ItemType Directory -Force -Path "$ws\automation\bridge" | Out-Null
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

Write-Host "===== Sprint 3.2 lifecycle regression ====="

# CYCLE 1: uninstall (no purge), reinstall
Write-Host ""
Write-Host "Cycle 1: uninstall (no purge), reinstall"
Write-Host "--- uninstall ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $ws
$allPass = (Check-TaskState "unregistered") -and $allPass
Write-Host "--- reinstall (-SkipRoundTrip) ---"
Ensure-WatcherInPlace
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -WorkspaceRoot $ws -SkipRoundTrip
Start-Sleep -Seconds 1
$allPass = (Check-TaskState "registered") -and $allPass

# CYCLE 2: uninstall with -PurgeData, reinstall
Write-Host ""
Write-Host "Cycle 2: uninstall -PurgeData, reinstall"
Write-Host "--- uninstall -PurgeData ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $ws -PurgeData
$allPass = (Check-TaskState "unregistered") -and $allPass
if (Test-Path "$ws\automation") {
    Write-Warning "  FAIL: automation/ still exists after -PurgeData"
    $allPass = $false
} else {
    Write-Host "  PASS: automation/ tree removed"
}
Write-Host "--- reinstall (-SkipRoundTrip) ---"
Ensure-WatcherInPlace
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -WorkspaceRoot $ws -SkipRoundTrip
Start-Sleep -Seconds 1
$allPass = (Check-TaskState "registered") -and $allPass

# CYCLE 3: uninstall, uninstall again (idempotency), reinstall
Write-Host ""
Write-Host "Cycle 3: uninstall, uninstall again (idempotency check), reinstall"
Write-Host "--- uninstall ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $ws
$allPass = (Check-TaskState "unregistered") -and $allPass
Write-Host "--- uninstall again (should be no-op) ---"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -WorkspaceRoot $ws
$allPass = (Check-TaskState "unregistered") -and $allPass
Write-Host "--- reinstall (full round-trip this time) ---"
Ensure-WatcherInPlace
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setup -WorkspaceRoot $ws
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
