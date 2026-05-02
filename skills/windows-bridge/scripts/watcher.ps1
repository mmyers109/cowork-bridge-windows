# watcher.ps1 - polling loop for the Cowork Windows bridge.
# Registered as a Scheduled Task action by setup-bridge.ps1.
# ASCII-only per LESSONS_LEARNED.md.
#
# Self-detach pattern (Sprint 1.0):
# When the Scheduled Task fires, it launches this script. The first invocation
# acts as a LAUNCHER: it spawns a detached copy of itself via Start-Process and
# exits with code 0. The detached copy has its own hidden console, fully
# decoupled from any caller's console-event signals (CTRL_CLOSE_EVENT etc.).
#
# Multi-extension dispatch (Sprint 1.1):
# Queue files are matched by extension and dispatched accordingly:
#   .ps1         -> powershell.exe -File <script>
#   .py          -> <python.exe> <script>          (python resolved from PATH)
#   .cmd / .bat  -> cmd.exe /c <script>
#   .json        -> envelope parsed; runs envelope.command via cmd.exe /c
#                   with optional env vars + timeout enforcement
#
# Protocol versioning (Sprint 1.2):
# Every result JSON includes "protocol_version": 1. Consumers should check
# this field for forward compatibility.
#
# Lockfile + health-check (Sprint 2):
# Detached watcher writes automation/bridge/watcher.lock with its PID, version,
# and start timestamp. Launcher reads the lockfile to detect an already-running
# detached watcher (additional defense alongside Get-CimInstance). The reserved
# queue filename "_health_check.json" gets an inline metadata response — bridge
# PID, uptime, scripts processed, last error, version — without going through
# any external process.

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$WorkspaceRoot,
    [int]$PollIntervalSec = 2,
    [int]$MtimeStableSec = 3,
    [switch]$IsDetached
)

$ErrorActionPreference = "Continue"

$ProtocolVersion = 1
$WatcherVersion = "1.0.0"
$DefaultTimeoutSec = 600
$HealthCheckFilename = "_health_check.json"

$logFile  = Join-Path $WorkspaceRoot "automation\bridge\watcher.log"
$lockFile = Join-Path $WorkspaceRoot "automation\bridge\watcher.lock"
$bridgeDir = Split-Path -Parent $logFile
if (-not (Test-Path $bridgeDir)) { New-Item -ItemType Directory -Path $bridgeDir -Force | Out-Null }

function Write-Log {
    param([string]$Message)
    $ts = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    $line = "$ts $Message"
    try { Add-Content -Path $logFile -Value $line -Encoding ASCII -ErrorAction SilentlyContinue } catch {}
}

function Test-LockfileLive {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return @{ Live = $false; Pid = $null; Reason = "no lockfile" } }
    try {
        $data = Get-Content -Path $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return @{ Live = $false; Pid = $null; Reason = "parse failed: $_" }
    }
    if (-not $data.pid) { return @{ Live = $false; Pid = $null; Reason = "no pid in lockfile" } }
    $proc = Get-Process -Id $data.pid -ErrorAction SilentlyContinue
    if (-not $proc) { return @{ Live = $false; Pid = $data.pid; Reason = "pid $($data.pid) not running" } }
    if ($proc.ProcessName -ne "powershell") { return @{ Live = $false; Pid = $data.pid; Reason = "pid $($data.pid) is not a powershell process (got $($proc.ProcessName))" } }
    return @{ Live = $true; Pid = $data.pid; Reason = "alive" }
}

# === Launcher branch: fork detached copy and exit ===
if (-not $IsDetached) {
    Write-Log "Launcher invoked. pid=$PID workspace=$WorkspaceRoot"

    # Lockfile-based existence check (primary).
    $lockCheck = Test-LockfileLive -Path $lockFile
    if ($lockCheck.Live) {
        Write-Log "Existing detached watcher running (lockfile pid=$($lockCheck.Pid)). Launcher exiting."
        exit 0
    } elseif ($lockCheck.Pid) {
        Write-Log "Stale lockfile detected ($($lockCheck.Reason)). Removing."
        Remove-Item -Path $lockFile -Force -ErrorAction SilentlyContinue
    }

    # CimInstance secondary check (belt-and-suspenders for cases where lockfile
    # got out of sync, e.g. crash without cleanup AND PID was reused).
    $existing = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object {
            $_.ProcessId -ne $PID -and
            $_.CommandLine -and
            $_.CommandLine -like "*watcher.ps1*" -and
            $_.CommandLine -like "*-IsDetached*" -and
            $_.CommandLine -like "*$WorkspaceRoot*"
        }
    if ($existing) {
        $existingPids = ($existing | ForEach-Object { $_.ProcessId }) -join ","
        Write-Log "CimInstance check found existing detached watcher pid=$existingPids. Launcher exiting."
        exit 0
    }

    $argList = @(
        "-NonInteractive",
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-WindowStyle", "Hidden",
        "-File", "`"$PSCommandPath`"",
        "-WorkspaceRoot", "`"$WorkspaceRoot`"",
        "-PollIntervalSec", $PollIntervalSec,
        "-MtimeStableSec", $MtimeStableSec,
        "-IsDetached"
    )
    Write-Log "Spawning detached watcher..."
    try {
        $proc = Start-Process -FilePath "powershell.exe" -ArgumentList $argList -WindowStyle Hidden -PassThru
        Write-Log "Detached watcher spawned pid=$($proc.Id). Launcher exiting."
    } catch {
        Write-Log "ERROR spawning detached watcher: $_"
        exit 1
    }
    exit 0
}

# === Detached watcher branch: actual polling loop ===

$queueDir   = Join-Path $WorkspaceRoot "automation\queue"
$resultsDir = Join-Path $WorkspaceRoot "automation\results"

foreach ($d in @($queueDir, $resultsDir)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

# Per-watcher mutable state (script scope so it persists across loop iterations).
$Script:WatcherStartedAt = Get-Date
$Script:ScriptsProcessed = 0
$Script:LastErrorAt = $null

function Write-ResultJson {
    param([string]$Path, [hashtable]$Data)
    $tmp = "$Path.tmp"
    $json = $Data | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding $false))
    Move-Item -Path $tmp -Destination $Path -Force
}

# Run a child process with a timeout, capturing merged stdout+stderr.
# Used for the JSON envelope path (the only path with a timeout in Sprint 1).
# Returns a hashtable: @{ Output = string; ExitCode = int; ExecError = string-or-null; TimedOut = bool }
function Invoke-WithTimeout {
    param(
        [Parameter(Mandatory=$true)][string]$FileName,
        [Parameter(Mandatory=$true)][string]$Arguments,
        [Parameter(Mandatory=$true)][int]$TimeoutSec,
        [hashtable]$EnvVars
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FileName
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    if ($EnvVars) {
        foreach ($key in $EnvVars.Keys) {
            $psi.EnvironmentVariables[$key] = [string]$EnvVars[$key]
        }
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    try {
        [void]$proc.Start()
    } catch {
        return @{ Output = ""; ExitCode = -1; ExecError = "Process start failed: $_"; TimedOut = $false }
    }

    # Drain streams concurrently to avoid deadlock (per LESSONS_LEARNED).
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    $completed = $proc.WaitForExit($TimeoutSec * 1000)
    $timedOut = $false
    $execError = $null

    if (-not $completed) {
        # Kill the entire process tree. Process.Kill() only terminates the immediate
        # process (cmd.exe), but its child processes (e.g. ping.exe) inherit the
        # output pipes and continue running, leaking past the timeout. taskkill /T
        # walks the tree and terminates everything spawned under $proc.
        try { & taskkill.exe /F /T /PID $proc.Id 2>&1 | Out-Null } catch {}
        try { $proc.WaitForExit(2000) | Out-Null } catch {}
        $timedOut = $true
        $execError = "Timeout after $TimeoutSec seconds"
    }

    # Wait briefly for streams to flush after process exit.
    try { $stdoutTask.Wait(2000) | Out-Null } catch {}
    try { $stderrTask.Wait(2000) | Out-Null } catch {}

    $stdout = ""
    $stderr = ""
    try { $stdout = $stdoutTask.Result } catch {}
    try { $stderr = $stderrTask.Result } catch {}

    return @{
        Output    = ($stdout + $stderr)
        ExitCode  = $proc.ExitCode
        ExecError = $execError
        TimedOut  = $timedOut
    }
}

# Write lockfile so the launcher and external tools can identify this watcher.
try {
    $lockData = @{
        pid             = $PID
        started_at      = $Script:WatcherStartedAt.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        watcher_version = $WatcherVersion
        workspace_root  = $WorkspaceRoot
    }
    [System.IO.File]::WriteAllText($lockFile, ($lockData | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))
} catch {
    Write-Log "WARN: failed to write lockfile: $_"
}

Write-Log "Watcher v2 starting (detached). Workspace=$WorkspaceRoot poll=${PollIntervalSec}s stable=${MtimeStableSec}s pid=$PID protocol=$ProtocolVersion version=$WatcherVersion"

$supportedExt = @(".ps1", ".py", ".cmd", ".bat", ".json")

while ($true) {
    try {
        $now = Get-Date
        $allFiles = Get-ChildItem -Path $queueDir -File -ErrorAction SilentlyContinue
        $scripts = $allFiles | Where-Object { $supportedExt -contains $_.Extension.ToLower() }

        foreach ($script in $scripts) {
            $taskId     = $script.BaseName
            $resultPath = Join-Path $resultsDir "$taskId.json"

            # Health-check special case: respond inline with bridge metadata.
            # Bypasses both the "skip if result exists" and the mtime-stable checks —
            # health probes need to always run (overwriting any prior result, so
            # callers can detect liveness via started_at), and they're tiny files
            # that don't sync-truncate. Move-Item -Force in Write-ResultJson
            # overwrites the prior result safely.
            if ($script.Name -eq $HealthCheckFilename) {
                Write-Log "Health-check probe received."
                $now2 = Get-Date
                $startedHc  = $now2.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
                $finishedHc = $startedHc
                $uptimeSec  = [int]($now2 - $Script:WatcherStartedAt).TotalSeconds

                $hcResult = @{
                    protocol_version       = $ProtocolVersion
                    id                     = $taskId
                    script_name            = $script.Name
                    script_type            = "health_check"
                    started_at             = $startedHc
                    finished_at            = $finishedHc
                    exit_code              = 0
                    output                 = ""
                    exec_error             = $null
                    ps_version             = $PSVersionTable.PSVersion.ToString()
                    computer               = $env:COMPUTERNAME
                    bridge_pid             = $PID
                    bridge_started_at      = $Script:WatcherStartedAt.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
                    bridge_uptime_seconds  = $uptimeSec
                    scripts_processed      = $Script:ScriptsProcessed
                    last_error_at          = $Script:LastErrorAt
                    watcher_version        = $WatcherVersion
                    workspace_root         = $WorkspaceRoot
                }
                Write-ResultJson -Path $resultPath -Data $hcResult
                Write-Log "Health-check responded: pid=$PID uptime=${uptimeSec}s processed=$($Script:ScriptsProcessed)"
                Remove-Item -Path $script.FullName -Force -ErrorAction SilentlyContinue
                continue
            }

            # Non-health-check files: skip if already processed and respect mtime stable.
            if (Test-Path $resultPath) { continue }

            $age = ($now - $script.LastWriteTime).TotalSeconds
            if ($age -lt $MtimeStableSec) { continue }

            $ext = $script.Extension.ToLower()
            Write-Log "Executing ($ext): $($script.Name)"
            $started = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

            $output    = ""
            $exit      = -1
            $execError = $null

            try {
                switch ($ext) {
                    ".ps1" {
                        $output = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script.FullName 2>&1 | Out-String)
                        $exit = $LASTEXITCODE
                    }
                    ".py" {
                        # Resolve a real Python interpreter. Try py launcher first (it's
                        # the official Windows route and never the Store stub). Then fall
                        # back to python.exe, but skip the Microsoft Store passthrough
                        # at %LOCALAPPDATA%\Microsoft\WindowsApps\python.exe which only
                        # opens the Store install prompt.
                        $py = Get-Command "py" -ErrorAction SilentlyContinue
                        if (-not $py) {
                            $candidate = Get-Command "python" -ErrorAction SilentlyContinue
                            if ($candidate -and $candidate.Source -notlike "*\WindowsApps\*") {
                                $py = $candidate
                            }
                        }
                        if (-not $py) {
                            $execError = "No working Python found on PATH. Install Python (e.g. 'winget install Python.Python.3.12') or ensure 'py' or 'python' resolves to a real interpreter, not the Microsoft Store stub at WindowsApps\python.exe."
                            $exit = -1
                        } else {
                            $output = (& $py.Source $script.FullName 2>&1 | Out-String)
                            $exit = $LASTEXITCODE
                        }
                    }
                    { $_ -eq ".cmd" -or $_ -eq ".bat" } {
                        $output = (& cmd.exe /c $script.FullName 2>&1 | Out-String)
                        $exit = $LASTEXITCODE
                    }
                    ".json" {
                        # Parse envelope
                        $envelopeText = Get-Content -Path $script.FullName -Raw -Encoding UTF8
                        $envelope = $null
                        try {
                            $envelope = $envelopeText | ConvertFrom-Json
                        } catch {
                            $execError = "Envelope JSON parse failed: $_"
                            $exit = -1
                        }
                        if ($envelope) {
                            # Validate protocol_version
                            if ($envelope.protocol_version -ne $ProtocolVersion) {
                                $execError = "Envelope protocol_version=$($envelope.protocol_version) does not match watcher protocol_version=$ProtocolVersion"
                                $exit = -1
                            } elseif (-not $envelope.command) {
                                $execError = "Envelope missing required 'command' field"
                                $exit = -1
                            } else {
                                $timeoutSec = $DefaultTimeoutSec
                                if ($envelope.timeout_seconds -is [int] -and $envelope.timeout_seconds -gt 0) {
                                    $timeoutSec = [int]$envelope.timeout_seconds
                                }
                                $envHash = $null
                                if ($envelope.env) {
                                    $envHash = @{}
                                    foreach ($prop in $envelope.env.PSObject.Properties) {
                                        $envHash[$prop.Name] = [string]$prop.Value
                                    }
                                }
                                $invoked = Invoke-WithTimeout `
                                    -FileName "cmd.exe" `
                                    -Arguments ("/c " + $envelope.command) `
                                    -TimeoutSec $timeoutSec `
                                    -EnvVars $envHash
                                $output = $invoked.Output
                                $exit = $invoked.ExitCode
                                $execError = $invoked.ExecError
                            }
                        }
                    }
                }
            } catch {
                $execError = $_.ToString()
            }

            $finished = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

            $result = @{
                protocol_version = $ProtocolVersion
                id               = $taskId
                script_name      = $script.Name
                script_type      = $ext.TrimStart(".")
                started_at       = $started
                finished_at      = $finished
                exit_code        = $exit
                output           = if ($null -eq $output) { "" } else { $output }
                exec_error       = $execError
                ps_version       = $PSVersionTable.PSVersion.ToString()
                computer         = $env:COMPUTERNAME
            }

            Write-ResultJson -Path $resultPath -Data $result
            Write-Log "Completed ($ext): $($script.Name) exit=$exit"

            $Script:ScriptsProcessed += 1
            if ($execError) {
                $Script:LastErrorAt = $finished
            }

            Remove-Item -Path $script.FullName -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Log "ERROR poll loop: $_"
        $Script:LastErrorAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    }
    Start-Sleep -Seconds $PollIntervalSec
}
