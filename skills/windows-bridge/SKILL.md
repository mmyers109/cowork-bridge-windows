---
name: windows-bridge
description: Execute scripts on the user's Windows host from inside Cowork's Linux sandbox. Use when the user asks Claude to run PowerShell, reach a Windows-only application (Excel COM, Active Directory, native installers), reach a device on the user's LAN (printers, IoT, on-prem APIs), or do anything the bash sandbox can't do because it's not running on Windows. Do NOT use for tasks the bash sandbox can already handle — the bridge is slower, less observable, and only meaningful for genuinely Windows-host-bound work.
---

# Windows Execution Bridge

A folder-watcher IPC bridge that lets Claude run scripts on the user's Windows host. Claude drops a script file into a queue folder; a Scheduled Task on the host picks it up, executes it, and writes the result back. Round-trip latency is ~200ms when the bridge is healthy.

## When to use

Reach for the bridge when a task requires:
- A native Windows executable (e.g. Excel COM automation, an installer, a vendor tool that only ships for Windows)
- Local Windows APIs (Active Directory, registry, Windows-only PowerShell modules)
- LAN access to devices on the user's network (printers, IoT, on-prem APIs)
- Anything bound to the user's specific machine state (their installed software, their network drives, their printers)

Do NOT reach for the bridge when:
- The bash sandbox can already do it — file ops, Linux tooling, anything reachable from the sandbox's network
- The user just wants a quick computation, text transformation, or analysis Claude can do directly

## Protocol

### Request: drop a script into `<workspace>/automation/queue/<id>.<ext>`

The basename (without extension) is the task ID. Convention: `NNN-verb-thing.ext` (e.g. `017-list-printers.ps1`).

| Extension | How it runs |
|---|---|
| `.ps1` | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File <script>` |
| `.py` | Real Python interpreter resolved via `py` launcher first, then `python.exe` (excluding the Microsoft Store stub at `WindowsApps\python.exe`). If no working Python, returns a clear error. |
| `.cmd` / `.bat` | `cmd.exe /c <script>` |
| `.json` | Parsed as an envelope (see below); runs `envelope.command` via `cmd.exe /c` with optional env vars and timeout |

Files with other extensions are ignored. Files newer than 3 seconds are skipped (mtime-stable check, avoids picking up mid-write files).

### JSON envelope schema

```json
{
  "protocol_version": 1,
  "command": "winget install Python.Python.3.12 --silent",
  "timeout_seconds": 600,
  "env": { "FOO": "bar" }
}
```

- `protocol_version` (required, int) — must equal `1`. Mismatch returns an `exec_error` and `exit_code: -1`.
- `command` (required, string) — single command line, runs via `cmd.exe /c`. Multi-step commands can use `&&` or `;`.
- `timeout_seconds` (optional, int, default 600) — kills the entire process tree (`taskkill /F /T`) if exceeded. Result includes `exec_error: "Timeout after N seconds"` and a non-zero exit code.
- `env` (optional, object) — env vars set for the child process only.

### Response: `<workspace>/automation/results/<id>.json`

```json
{
  "protocol_version": 1,
  "id": "017-list-printers",
  "script_name": "017-list-printers.ps1",
  "script_type": "ps1",
  "started_at": "2026-05-01T15:14:49.202Z",
  "finished_at": "2026-05-01T15:14:49.347Z",
  "exit_code": 0,
  "output": "<merged stdout+stderr>",
  "exec_error": null,
  "ps_version": "5.1.26100.8328",
  "computer": "MATT-DESKTOP"
}
```

- Stdout and stderr are merged into `output` (separation deferred to Sprint 2).
- `exec_error` is `null` when execution proceeded normally (even if the script itself returned non-zero). It's a string when the watcher failed to launch/run the script — wrong protocol version, missing Python, timeout, JSON parse failure, etc.
- Always check `protocol_version` before parsing other fields — surfaces clean errors if the watcher is older/newer than expected.

## Task naming

Each workspace gets its own Scheduled Task name, derived deterministically: `CoworkBridge-<first 8 hex chars of MD5(lowercased-workspace-path)>`. Two Cowork projects on the same Windows host get distinct bridges automatically. Override with `setup-bridge.ps1 -TaskName <name>` if needed.

## PowerShell gotchas to inherit when writing `.ps1` scripts

- **ASCII-only** — no em-dashes, smart quotes, or unicode. PS 5.1 mishandles them in script files.
- **Never assign to PS auto-variables** (`$pid`, `$pwd`, `$host`, `$home`, `$args`, etc.) — assignment silently fails and reads return the system value.
- **Don't use `Start-Process -Wait` with redirected I/O** in headless context — it hangs because streams don't drain. Use the call operator with `2>&1` instead, OR use `System.Diagnostics.Process` with explicit async stream draining.
- **Inline `if`-as-expression doesn't work in PS 5.1** — `$x = if (cond) { y } else { z }` parses but PS 5.1 evaluates `if` as a statement only. Wrap in `$( ... )` or assign separately.

## Install / uninstall

Use the `/install-bridge` and `/uninstall-bridge` slash commands.
