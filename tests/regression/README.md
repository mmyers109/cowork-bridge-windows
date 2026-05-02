# Regression test suite — `cowork-bridge-windows`

Eight canonical tests + one manual test, covering every dispatch path and error mode shipped in Sprint 1.

## How to run

These are *fixture* test files, not an automated runner — Sprint 2 will add a runner once the health-check surface is in place. To run manually:

1. **Pick a target workspace** with a registered, running bridge.
2. **Generate unique IDs** so the watcher doesn't skip already-processed scripts. Suggested: prefix each filename with a timestamp (e.g. `20260501-150000-01-ps1-sanity.ps1`). Watcher skips files where `results/<id>.json` already exists.
3. **Copy each test file into `<workspace>/automation/queue/`** with the new ID.
4. **Wait ~10 seconds**, then read `<workspace>/automation/results/<id>.json` for each.
5. **Verify** against the expected behavior below.

Most tests complete in under 200ms. The timeout test takes ~2 seconds.

## Test catalogue

| # | File | Path | Expected exit | Expected `exec_error` | Notes |
|---|---|---|---|---|---|
| 1 | `01-ps1-sanity.ps1` | `.ps1` | 0 | `null` | Output contains `ps1 sanity check` |
| 2 | `02-py-dispatch.py` | `.py` | 0 | `null` | Output contains `Python version: ...`. Requires Python on host (via `py` launcher or non-Store-stub `python`). |
| 3 | `03-cmd-dispatch.cmd` | `.cmd` | 0 | `null` | Output contains `cmd dispatch test` |
| 4 | `04-json-envelope-basic.json` | `.json` | 0 | `null` | Output contains `json envelope basic test` |
| 5 | `05-json-bad-version.json` | `.json` | -1 | `Envelope protocol_version=99 does not match watcher protocol_version=1` | Validates protocol version mismatch error |
| 6 | `06-json-missing-command.json` | `.json` | -1 | `Envelope missing required 'command' field` | Validates required-field check |
| 7 | `07-json-env-var.json` | `.json` | 0 | `null` | Output contains `BRIDGE_TEST_VAR is hello-from-claude`; verifies env passthrough |
| 8 | `08-json-timeout.json` | `.json` | non-zero | `Timeout after 2 seconds` | Output should contain only ~3 ping replies (not 5) — proves `taskkill /F /T` killed the process tree, not just `cmd.exe` |

## Schema invariants (every result)

- `protocol_version` field equals `1`
- `script_type` field equals one of `ps1`, `py`, `cmd`, `bat`, `json`
- `id`, `script_name`, `started_at`, `finished_at`, `ps_version`, `computer` all present
- `output`, `exec_error`, `exit_code` always present (may be empty/null/-1)

## Manual test — watcher persistence (Sprint 1.0)

Cannot be expressed as a queue file because it requires actively closing the launcher's PowerShell window. To execute:

1. Run `setup-bridge.ps1` from a fresh PowerShell window. Wait for "Setup complete. Bridge is live."
2. Close that PowerShell window (X out — do not type `exit` first).
3. Drop any of the regression test files (e.g. `01-ps1-sanity.ps1` with a fresh ID) into `<workspace>/automation/queue/`.
4. Wait 10 seconds. The detached watcher should still pick it up and produce a result.
5. Verify by checking `<workspace>/automation/bridge/watcher.log` — there should be a `Detached watcher spawned pid=...` entry from the launcher and subsequent execution log entries from the detached watcher.

If the test fails (no result file appears, log shows no detached watcher start), the self-detach pattern is broken.
