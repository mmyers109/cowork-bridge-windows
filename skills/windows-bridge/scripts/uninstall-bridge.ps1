# uninstall-bridge.ps1 - clean teardown of a Cowork Windows bridge.
# Idempotent: re-running on a clean system is a no-op.
# ASCII-only per LESSONS_LEARNED.md.
#
# What it does:
#   1. Stop + unregister the Scheduled Task for this workspace
#   2. Kill watcher processes filtered by workspace path (other bridges untouched)
#   3. Remove lockfile
#   4. With -PurgeData: also remove automation/queue, automation/results,
#      automation/bridge (deletes watcher.log too)
#
# Workspace and task-name are auto-derived using the same algorithm as
# setup-bridge.ps1 — pass -TaskName explicitly only if you've overridden it.

[CmdletBinding()]
param(
    [string]$WorkspaceRoot,
    [string]$TaskName,
    [switch]$PurgeData
)

$ErrorActionPreference = "Continue"

# Resolve $WorkspaceRoot (same fallback chain as setup-bridge.ps1).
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

# Compute default TaskName from workspace-path hash (same as setup-bridge.ps1).
if (-not $TaskName) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($WorkspaceRoot.ToLower())
    $hash = [System.BitConverter]::ToString($md5.ComputeHash($bytes)).Replace('-','').Substring(0,8).ToLower()
    $TaskName = "CoworkBridge-$hash"
}

Write-Host "Cowork Windows bridge - uninstall"
Write-Host ("  WorkspaceRoot: " + $WorkspaceRoot)
Write-Host ("  TaskName:      " + $TaskName)
Write-Host ("  PurgeData:     " + $PurgeData.IsPresent)
Write-Host ""

$didSomething = $false

# 1. Stop + unregister scheduled task (if registered).
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    Write-Host ("Stopping scheduled task: " + $TaskName)
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
    Write-Host ("Unregistering scheduled task: " + $TaskName)
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    $didSomething = $true
} else {
    Write-Host ("No scheduled task '" + $TaskName + "' registered.")
}

# 2. Kill watcher processes for this workspace only.
# Filter by both watcher.ps1 AND the workspace path so other Cowork bridges on
# the same host are not affected.
$orphans = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object {
        $_.CommandLine -and
        $_.CommandLine -like "*watcher.ps1*" -and
        $_.CommandLine -like "*$WorkspaceRoot*"
    }
if ($orphans) {
    foreach ($o in $orphans) {
        Write-Host ("Killing watcher pid=" + $o.ProcessId)
        try {
            Stop-Process -Id $o.ProcessId -Force -ErrorAction SilentlyContinue
            $didSomething = $true
        } catch {}
    }
} else {
    Write-Host "No watcher processes running for this workspace."
}

# 3. Remove lockfile (always — it's stale once watchers are killed).
$lockFile = Join-Path $WorkspaceRoot "automation\bridge\watcher.lock"
if (Test-Path $lockFile) {
    Write-Host ("Removing lockfile: " + $lockFile)
    Remove-Item -Path $lockFile -Force -ErrorAction SilentlyContinue
    $didSomething = $true
}

# 4. With -PurgeData, remove the entire automation/ tree.
if ($PurgeData) {
    $automationDir = Join-Path $WorkspaceRoot "automation"
    if (Test-Path $automationDir) {
        Write-Host ("Removing automation/ tree: " + $automationDir)
        Remove-Item -Path $automationDir -Recurse -Force -ErrorAction SilentlyContinue
        $didSomething = $true
    } else {
        Write-Host "No automation/ tree to purge."
    }
}

Write-Host ""
if ($didSomething) {
    Write-Host "Bridge uninstall complete."
} else {
    Write-Host "Already uninstalled - nothing to do."
}
exit 0
