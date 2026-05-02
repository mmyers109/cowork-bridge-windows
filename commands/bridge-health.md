---
description: Check the Cowork Windows execution bridge's health (PID, uptime, scripts processed)
---

# /bridge-health

Probes the bridge to verify it's alive and report metadata. Useful before kicking off long-running work or when something seems off.

## When the user invokes /bridge-health

1. **Identify the workspace folder.** This is the Cowork-mounted project folder. Health-check is per-workspace — each project's bridge has its own metadata.

2. **Capture probe time.** Note the current UTC time (call it `$probeTime`) — you'll use it to distinguish a fresh response from a stale leftover.

3. **Drop a probe** at `<workspace>/automation/queue/_health_check.json` with the minimal payload:

   ```json
   { "protocol_version": 1 }
   ```

   The reserved filename `_health_check.json` triggers special-case handling in the watcher — no command runs, just metadata returned. The watcher overwrites any prior result file, so a fresh response always replaces stale state.

4. **Poll for a fresh response** at `<workspace>/automation/results/_health_check.json` for up to 10 seconds. Each iteration: read the file (if present) and parse `started_at`. A response is fresh if `result.started_at >= $probeTime - 5s` (5s clock-skew tolerance). Stale results (older `started_at`) are leftovers from a prior probe — keep polling.

   The watcher's poll interval is 2s, so a healthy bridge typically writes a fresh result within 2-4 seconds of the drop.

5. **Read and surface the metadata.** Parse the result JSON and present these fields to the user:
   - `bridge_pid` — process ID of the running detached watcher
   - `bridge_uptime_seconds` — how long since the watcher started
   - `scripts_processed` — number of scripts the watcher has executed since start
   - `last_error_at` — timestamp of the most recent error (`null` if none)
   - `watcher_version` and `protocol_version` — for compatibility checks
   - `computer` — which Windows machine the bridge is running on

6. **Verify protocol_version is `1`** before parsing the rest. If it's different, surface a clear "watcher version mismatch — reinstall via /install-bridge" message.

7. **No cleanup needed.** The watcher overwrites the result file on each probe, so stale entries don't accumulate. (Compare to non-health-check requests, where the watcher deletes the queued script after running — for health-check, the queued probe is also deleted; only the result file persists, and it gets overwritten next probe.)

## Offline / failure paths

- **No fresh result after 10 seconds** (file missing OR `started_at` always older than `$probeTime - 5s`) → bridge is unresponsive. Tell the user: "Bridge didn't respond. Either the watcher isn't running, or it's hung. Try `/install-bridge` to reset, or check Task Scheduler manually for `CoworkBridge-<hash>`."
- **Lockfile missing or stale** (the user might ask you to check) — read `<workspace>/automation/bridge/watcher.lock`. If absent, no watcher has ever started here. If present with a PID that's not actually running, the watcher crashed without cleanup.
- **Result file present but malformed JSON** → something corrupted. Recommend reinstall.

## Recommended verification flow when "something feels off"

1. Run `/bridge-health` first.
2. If the response shows non-zero `last_error_at` recently, dig into `<workspace>/automation/bridge/watcher.log` for the error context.
3. If the response is missing entirely, escalate to `/install-bridge` to re-register the task and respawn the watcher.
