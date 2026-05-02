# setup-bridge.ps1 - one-time installer for the Cowork Windows bridge.
# Idempotent: re-running stops the running task, kills orphan watcher processes,
# and re-registers cleanly. Run from any PowerShell 5.1+ window.
# ASCII-only per LESSONS_LEARNED.md.
#
# Sprint 0 status: prototype mirror, with one carve-out: default $TaskName is now
# workspace-derived (CoworkBridge-<8 hex>) so two Cowork projects on the same host
# don't collide. Sprint 2 will add the lockfile + health-check pieces of multi-bridge.

[CmdletBinding()]
param(
    [string]$WorkspaceRoot,
    [string]$TaskName,
    [int]$PollIntervalSec = 2,
    [switch]$SkipRoundTrip
)

$ErrorActionPreference = "Stop"

# Resolve $WorkspaceRoot AFTER param block so $PSScriptRoot is populated.
# PS 5.1 sometimes has $PSScriptRoot empty in default-param expressions.
if (-not $WorkspaceRoot) {
    $scriptDir = $null
    if ($PSScriptRoot) { $scriptDir = $PSScriptRoot }
    elseif ($PSCommandPath) { $scriptDir = Split-Path -Parent $PSCommandPath }
    elseif ($MyInvocation.MyCommand.Path) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
    if (-not $scriptDir) {
        Write-Error "Could not determine script directory. Pass -WorkspaceRoot explicitly."
        exit 1
    }
    $WorkspaceRoot = (Resolve-Path (Join-Path $scriptDir "..\..")).Path
}

# Default $TaskName: deterministic per-workspace hash so multiple Cowork projects
# on the same host get distinct tasks. Lowercase the path so case differences
# in the same logical folder don't change the hash.
if (-not $TaskName) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($WorkspaceRoot.ToLower())
    $hash = [System.BitConverter]::ToString($md5.ComputeHash($bytes)).Replace('-','').Substring(0,8).ToLower()
    $TaskName = "CoworkBridge-$hash"
}

Write-Host "Cowork Windows bridge - one-time setup"
Write-Host ("  WorkspaceRoot: " + $WorkspaceRoot)
Write-Host ("  TaskName:      " + $TaskName)
Write-Host ("  Poll interval: " + $PollIntervalSec + "s")
Write-Host ("  PS version:    " + $PSVersionTable.PSVersion.ToString())
Write-Host ""

# 1. Folders
foreach ($sub in @("automation\queue", "automation\results", "automation\bridge")) {
    $p = Join-Path $WorkspaceRoot $sub
    if (-not (Test-Path $p)) {
        New-Item -ItemType Directory -Path $p -Force | Out-Null
        Write-Host ("Created folder: " + $sub)
    }
}

$watcherPath = Join-Path $WorkspaceRoot "automation\bridge\watcher.ps1"
if (-not (Test-Path $watcherPath)) {
    Write-Error "watcher.ps1 not found at $watcherPath. Aborting."
    exit 1
}

# 2. Stop running task if any (Unregister doesn't kill running instances)
$existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host ("Stopping existing scheduled task: " + $TaskName)
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
    Write-Host ("Removing existing scheduled task: " + $TaskName)
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

# 3. Kill any orphan powershell.exe instances running watcher.ps1 (by command-line match)
$watcherEsc = $watcherPath.Replace('\','\\')
$orphans = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and ($_.CommandLine -like "*$watcherPath*" -or $_.CommandLine -like "*$watcherEsc*") }
if ($orphans) {
    foreach ($o in $orphans) {
        Write-Host ("Killing orphan watcher pid=" + $o.ProcessId)
        try { Stop-Process -Id $o.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
    }
}

# 4. Register new task
# -NonInteractive: detach watcher from console-session signal handling so it
# survives the launching shell's CTRL_CLOSE_EVENT. Without this, closing the
# PowerShell window where setup-bridge.ps1 was run kills the watcher with
# STATUS_CONTROL_C_EXIT (0xC000013A). AtLogon-triggered starts don't have this
# problem because there's no parent console — but manual installs do.
$argString = '-NonInteractive -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -WorkspaceRoot "' + $WorkspaceRoot + '" -PollIntervalSec ' + $PollIntervalSec

$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argString
$trigger = New-ScheduledTaskTrigger -AtLogon -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit (New-TimeSpan -Days 365) `
    -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal | Out-Null
Write-Host ("Registered scheduled task: " + $TaskName)

Start-ScheduledTask -TaskName $TaskName
Write-Host "Started task. Sleeping 5s for watcher to come up..."
Start-Sleep -Seconds 5

if ($SkipRoundTrip) {
    Write-Host "Skipping round-trip test (--SkipRoundTrip)."
    exit 0
}

# 5. Hello-world round-trip
$testId = "_setup_test_" + (Get-Date -Format "yyyyMMddHHmmss")
$testScript = "Write-Output 'Cowork Windows bridge hello world'`r`nWrite-Output ('PS version: ' + `$PSVersionTable.PSVersion.ToString())`r`nWrite-Output ('Computer: ' + `$env:COMPUTERNAME)`r`nWrite-Output ('User: ' + `$env:USERNAME)`r`n"

$queuePath  = Join-Path $WorkspaceRoot ("automation\queue\" + $testId + ".ps1")
$resultPath = Join-Path $WorkspaceRoot ("automation\results\" + $testId + ".json")

[System.IO.File]::WriteAllText($queuePath, $testScript, (New-Object System.Text.ASCIIEncoding))
Write-Host ("Dropped test script: " + $testId + ".ps1")
Write-Host "Waiting up to 30s for round-trip..."

$deadline = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $deadline) {
    if (Test-Path $resultPath) {
        Write-Host ""
        Write-Host "*** Round-trip succeeded ***"
        Write-Host ("Result file: " + $resultPath)
        Write-Host "--- contents ---"
        Get-Content $resultPath
        Write-Host "--- end ---"
        Write-Host ""
        Write-Host "Setup complete. Bridge is live."
        exit 0
    }
    Start-Sleep -Seconds 1
}

Write-Error "Round-trip failed - no result file after 30s. Check Task Scheduler ('$TaskName') and automation/bridge/watcher.log."
exit 1
