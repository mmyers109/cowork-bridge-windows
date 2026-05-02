---
description: Uninstall the Cowork Windows execution bridge from this project's workspace
---

# /uninstall-bridge

Tears down the bridge cleanly: stops the watcher, unregisters its Scheduled Task, removes the lockfile. Optionally purges all queue/results/log data with `-PurgeData`. Idempotent — safe to re-run on a clean system.

## When the user invokes /uninstall-bridge

1. **Identify the workspace folder** (Cowork-mounted project folder).
2. **Identify the plugin's source directory** (the path containing `skills/windows-bridge/scripts/uninstall-bridge.ps1`).
3. **Ask the user whether to purge data.** Options:
   - **Keep data** (default) — preserves `automation/queue/`, `automation/results/`, `automation/bridge/watcher.log`. Useful if you might reinstall later or want to inspect prior runs.
   - **Purge data** — removes the entire `automation/` tree along with the bridge state. Use for a fully clean slate.

4. **Print the appropriate PowerShell paste**, with `<plugin-source>` and `<workspace>` substituted:

   **Without purge:**
   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<plugin-source>\skills\windows-bridge\scripts\uninstall-bridge.ps1" -WorkspaceRoot "<workspace>"
   ```

   **With purge:**
   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<plugin-source>\skills\windows-bridge\scripts\uninstall-bridge.ps1" -WorkspaceRoot "<workspace>" -PurgeData
   ```

5. **Tell the user:** "Run this paste in a PowerShell window. It will print 'Bridge uninstall complete.' (or 'Already uninstalled — nothing to do.' if there's no bridge here). You can close the window after."

6. **Verify** by checking that the Scheduled Task no longer exists in Task Scheduler. The user can run `/install-bridge` later to set up a fresh bridge if needed.

## Notes

- **Idempotent.** Re-running on a clean system is a no-op — reports "Already uninstalled" rather than erroring.
- **Workspace-scoped.** The script only kills watchers tied to THIS workspace path, so other Cowork bridges on the same Windows host are unaffected.
- **Task name auto-derived.** The script computes the same MD5-hash-based task name that `setup-bridge.ps1` used at install time. No need to remember or pass `-TaskName` unless you overrode it during install.
