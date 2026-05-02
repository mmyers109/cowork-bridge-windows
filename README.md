# cowork-bridge-windows

A Cowork plugin that lets Claude execute scripts on the user's Windows host from inside Cowork's Linux sandbox. Solves a real gap: the sandbox can't reach native Windows tools (PowerShell, Excel COM, Active Directory, vendor installers) or anything on the user's LAN (printers, IoT, on-prem APIs). The bridge runs scripts as the user's interactive session and writes structured results back to the workspace folder. Round-trip latency is ~200ms when the bridge is healthy.

```
/plugin install mmyers109/cowork-bridge-windows
```

License: MIT.

## When to reach for it

The bridge is the right tool when a task requires a Windows-specific runtime or local network reach. Concrete examples: automating Excel via COM, querying Active Directory, running a vendor's `.exe` installer, talking to a 3D printer or IoT device on the local network, reading the Windows registry, calling a Windows-only PowerShell module. Anything bound to *this specific user's machine state* (their installed software, their network drives, their local services) flows through the bridge.

The bridge is the *wrong* tool for anything Cowork's bash sandbox can already do. File operations, Linux tooling, network fetches that work from the sandbox, text transformations, computations — all of those are faster, more observable, and don't need the bridge. Reach for the bridge only when you've confirmed the bash sandbox can't do the work.

## Install

Use the `/install-bridge` command. Claude prints two PowerShell pastes for you to run once on your Windows host. The first places `watcher.ps1` in your workspace's `automation/bridge/` folder; the second runs `setup-bridge.ps1`, which registers a Scheduled Task with an `AtLogon` trigger plus restart-on-failure, spawns the watcher in detached form, and runs a hello-world round-trip to confirm everything is live. You'll see the assigned task name (`CoworkBridge-<8 hex chars>`) printed in the banner — capture it; the uninstall flow recomputes it deterministically, so you generally don't need to remember it.

Once the install succeeds you can close that PowerShell window. The detached watcher persists. If you log out and back in, the AtLogon trigger restarts it automatically.

### Worked example: fresh install through first round-trip

1. **In Cowork, run `/install-bridge`.** Claude reads your workspace folder and the plugin source path, then prints two paste blocks.
2. **Paste both into a Windows PowerShell window.** The second paste's last line should read `Setup complete. Bridge is live.`
3. **Close the PowerShell window.**
4. **Ask Claude to run something Windows-specific.** For instance, "list the printers attached to my machine." Claude writes a script like the following to `<workspace>/automation/queue/list-printers.ps1`:
   ```powershell
   Get-Printer | Select-Object Name, DriverName, PortName | Format-Table
   ```
5. **Within 5 seconds**, the watcher picks up the file, executes it as your interactive user, and writes the result to `<workspace>/automation/results/list-printers.json`. The result includes the script's stdout/stderr (merged), exit code, started/finished timestamps, computer name, and protocol version.
6. **Claude reads the result file** and shows you the printer list in chat.

That's the full loop. The same flow handles `.py`, `.cmd`/`.bat`, and JSON command envelopes (see [Protocol](#protocol) below).

## Uninstall

Use `/uninstall-bridge`. Claude asks whether you want to keep the queue/results data or purge it (`-PurgeData`), then prints a single paste that runs `uninstall-bridge.ps1`. The script is idempotent: running it on a clean system reports "Already uninstalled - nothing to do." It only kills watchers tied to *this* workspace path, so other Cowork projects on the same Windows host stay running.

## Health check

Use `/bridge-health`. Claude drops a `_health_check.json` probe and reads back metadata: bridge PID, uptime in seconds, scripts processed since start, last-error timestamp (if any), watcher version, protocol version, and which Windows machine the bridge is running on. The slash command compares the response's `started_at` to the probe time so a stale result file from a prior probe can't fake liveness — if the watcher is dead, the comparison surfaces "bridge offline" with a recovery suggestion.

## Protocol

Drop a script into `<workspace>/automation/queue/<id>.<ext>`. The basename (without extension) becomes the task ID. Files newer than 3 seconds are skipped (mtime-stable check, dodges OneDrive mid-write reads).

| Extension | How it runs |
|---|---|
| `.ps1` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File <script>` |
| `.py` | Real Python interpreter resolved via `py` launcher first, then `python.exe` (Microsoft Store passthrough at `WindowsApps\python.exe` is skipped automatically) |
| `.cmd` / `.bat` | `cmd.exe /c <script>` |
| `.json` | Parsed as an envelope — runs `envelope.command` via `cmd.exe /c` with optional env vars and timeout |

The JSON envelope schema is `{ "protocol_version": 1, "command": "...", "timeout_seconds": 600, "env": {...} }`. Only `command` is required; `protocol_version` must equal 1. Timeout defaults to 600s and is enforced via `taskkill /F /T` so the entire process tree dies (not just the immediate child).

Every result `<workspace>/automation/results/<id>.json` includes `protocol_version: 1`, `script_type` (one of `ps1`/`py`/`cmd`/`bat`/`json`/`health_check`), `id`, `script_name`, `started_at`, `finished_at`, `exit_code`, `output` (stdout+stderr merged), `exec_error` (null on happy path; a string when the watcher itself failed to launch the script), `ps_version`, and `computer`. Always check `protocol_version` before parsing the rest.

## Architecture

```
[ Claude (Cowork Linux sandbox) ]
        |
        v  drops <id>.<ext> via the workspace mount
[ Workspace folder ]
   automation/
     queue/        <- Claude writes here; watcher polls
     results/      <- watcher writes here; Claude reads
     bridge/
       watcher.ps1
       watcher.lock      (PID + start metadata)
       watcher.log       (rolling event log)
        |
        v  polls every 2s, dispatches by extension
[ Windows Scheduled Task "CoworkBridge-<hash>" ]
   - Trigger: AtLogon, restart-on-failure
   - Principal: user-interactive (not SYSTEM)
   - Action: launcher branch of watcher.ps1
        |
        v  spawns detached child, exits cleanly
[ Detached watcher process ]
   - Hidden console, no parent shell ties
   - Polling loop: handle health-check, then dispatch by ext
   - Writes result.json atomically (temp + Move-Item -Force)
   - Removes processed queue file
```

The Scheduled Task action is the *launcher* branch of `watcher.ps1`. It detects whether a detached watcher is already running for this workspace (via lockfile + a process-listing check), and either skips spawn (existing watcher takes over) or spawns a fresh one and exits with code 0. The detached watcher has its own hidden console — completely decoupled from the launching shell's signal handling — which is why closing the PowerShell window where setup ran doesn't kill the watcher.

## Multi-bridge

Each workspace gets its own Scheduled Task name, derived from the lowercased workspace path: `CoworkBridge-<first 8 hex chars of MD5>`. Two Cowork projects on the same Windows host get distinct task names automatically, distinct lockfiles in their respective `automation/bridge/` folders, and distinct queue/results pipes. They don't see each other's files. `setup-bridge.ps1 -TaskName <name>` overrides the default if you want a stable name (useful when migrating from a prior install).

Health-checks, uninstalls, and orphan kills are all workspace-scoped — the uninstall script only targets watchers whose command-line includes this workspace's path, so cleaning up one bridge can't accidentally take down another.

## Security model

Scripts run as **the user's interactive session**, not SYSTEM. They have exactly the permissions the user has — they can read and write anywhere the user can, run any program the user can, but they cannot escalate to admin (no UAC bypass) and cannot survive a logout (the AtLogon trigger relaunches them on next login).

Anything dropped into the queue executes. There is **no per-script signature check, allowlist, or sandboxing**. The trust model is "if you have write access to the queue folder, you can execute anything as the user." In practice, the queue folder is reachable by Cowork (through the mount) and by the local user — the same trust boundary as a script the user would write themselves.

The Scheduled Task action passes `-ExecutionPolicy Bypass`, which is per-process. Your interactive PowerShell sessions can have any execution policy they want without affecting the bridge, and vice versa. Worth knowing if you have a restrictive ExecutionPolicy and were expecting it to gate the bridge.

If you want to revoke the bridge, run `/uninstall-bridge`. That stops the watcher, unregisters the Scheduled Task, and (with `-PurgeData`) wipes the queue/results/log state. Re-installing later doesn't carry forward any prior state.

## Troubleshooting

**The bridge isn't picking up my scripts.** Run `/bridge-health`. If you get a clean response, the bridge is alive — check the queue file's mtime (the watcher waits 3 seconds for files to stop changing before executing them, to avoid mid-sync reads). If `/bridge-health` reports offline, run `/install-bridge` to re-register and respawn.

**Closing my PowerShell window killed the watcher.** Pre-Sprint-1 versions had this bug. The current watcher self-detaches via `Start-Process` so it's decoupled from any caller's console. If you're still seeing this, you may be running an old `watcher.ps1` — re-run `/install-bridge` to deploy the latest from the plugin source.

**Python script fails with "Python was not found... Microsoft Store" message.** Your `python` on PATH resolves to the Windows Store passthrough at `%LocalAppData%\Microsoft\WindowsApps\python.exe`, which is a no-op stub. Either install a real Python (`winget install Python.Python.3.12`) or ensure `py` (the Windows Python launcher) is on PATH ahead of the stub. The watcher tries `py` first specifically to avoid this case.

**Timeout fires but my command's full output appears in the result.** Pre-Sprint-1 versions only killed the immediate `cmd.exe` process; child processes like `ping.exe` or `winget.exe` would inherit the output pipe and keep running. The current watcher uses `taskkill /F /T` to walk the process tree. If you're seeing this, you may be running an old watcher — same remedy: `/install-bridge` redeploy.

**Two Cowork projects' bridges seem to interfere.** They shouldn't — each gets its own task name, lockfile, and queue. If you're seeing crosstalk, run `/bridge-health` in each project and compare `bridge_pid`/`workspace_root` to confirm distinct watchers. If they're somehow the same, you may have manually overridden `-TaskName` to the same value in both.

**My script has a non-ASCII character (em-dash, smart quote, curly apostrophe) and PS 5.1 chokes.** PowerShell 5.1 reads scripts as cp1252 by default. Stick to ASCII in `.ps1` files dropped to the queue. Same caution applies to Python scripts that print non-ASCII without an explicit encoding header.

**OneDrive sync delay is slowing my round-trips.** Local file writes (Cowork mount → host) typically propagate instantly because both are looking at the same OneDrive folder on disk. If you're seeing multi-second delays, check OneDrive's status icon — sometimes it falls behind on busy folders. The watcher's mtime-stable check (3 seconds) is also a built-in safety against mid-sync reads, so very fast successive writes can wait an extra cycle.

**The "automation/" folder is full of old result files.** Result files accumulate over time. Run `/uninstall-bridge` with `-PurgeData` to wipe everything (you'll need to reinstall after), or just delete the `automation/results/` folder manually — the watcher will recreate it.

## Performance notes

Round-trip latency for a typical script: 150-250ms when the bridge is alive and the script itself is fast. The bridge polls every 2 seconds, so worst-case wait before the watcher notices a fresh queue file is ~5 seconds (3s mtime-stable + 2s poll). Health-check probes bypass the mtime-stable check and respond on the next poll cycle (typically under 3 seconds). The setup self-test typically completes in 8-12 seconds end-to-end including the 5-second post-task-start sleep.

The watcher's resource footprint is negligible — a hidden PowerShell process polling a small folder every 2 seconds, ~50MB working set, near-zero CPU when idle. It does keep one PowerShell process alive continuously per active workspace.
