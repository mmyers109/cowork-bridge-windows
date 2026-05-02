---
description: Install the Cowork Windows execution bridge in this project's workspace
---

# /install-bridge

The bridge install has a chicken-and-egg moment: until setup runs, no bridge exists, so Claude can't execute on the host. The user pastes two PowerShell commands once. After that, Claude operates the bridge through the workspace folder for everything.

## When the user invokes /install-bridge

1. Identify the user's project workspace folder (the folder Cowork has mounted as the project's working directory).
2. Identify this plugin's source directory (the path containing `skills/windows-bridge/scripts/watcher.ps1` and `setup-bridge.ps1`).
3. Compose two PowerShell pastes with those paths substituted:

   **Paste 1 — place the watcher in the workspace's bridge folder:**

   ```
   $ws = "<workspace-path>"
   $plugin = "<plugin-source-path>"
   New-Item -ItemType Directory -Force -Path "$ws\automation\bridge" | Out-Null
   Copy-Item "$plugin\skills\windows-bridge\scripts\watcher.ps1" "$ws\automation\bridge\watcher.ps1" -Force
   ```

   **Paste 2 — register the task and run a self-test:**

   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<plugin-source-path>\skills\windows-bridge\scripts\setup-bridge.ps1" -WorkspaceRoot "<workspace-path>"
   ```

4. Tell the user: "Run paste 1, then paste 2. Setup will print the assigned task name and 'Setup complete. Bridge is live.' Close the PowerShell window when done — the watcher self-detaches and persists."
5. Verify by reading `<workspace>/automation/results/` for the most recent `_setup_test_*.json`. It should have `exit_code: 0` and `protocol_version: 1`.
6. Capture the assigned task name (`CoworkBridge-<8 hex>`) from the setup banner. Either reference it in chat or recompute later from the workspace path.

## Notes

- **Idempotent.** Re-running setup stops the prior task, kills orphan watcher processes, and re-registers fresh. Safe to use for upgrades.
- **Distinct per workspace.** Task name is the MD5 hash of the lowercased workspace path, so multiple Cowork projects on the same Windows host don't collide.
- **Persists across reboots.** The task uses an AtLogon trigger; the watcher comes back automatically after the user logs in.
