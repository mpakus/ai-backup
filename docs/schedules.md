# Scheduled backups and version history

AI Backup supports Claude Code, Codex, Cursor legacy SQLite and Antigravity App. Each schedule covers one agent and one source. Several schedules can share a destination. The same [provider limits](compatibility.md) apply to manual and automatic backups.

## Set up a schedule

1. Choose an agent in **Back Up**. Connect its source and choose a destination on a local or directly attached drive. Use separate folders for separate vault passwords.
2. Check the chats to keep. Search filters the list without changing the selection. **Select Only Shown** narrows the selection to search results.
3. Click **Schedule…** and choose hourly, every 6 hours, daily or weekly. These intervals are measured from the end of the last successful run. They can shift with sleep and daylight saving time.
4. When every chat is selected, **Include all chats found in future scans** starts checked. Clear it to freeze today's selection. A subset always tracks only the selected chat identities. A moved, compressed or renamed file can require a new selection. Missing selections produce a warning if any selected chats remain readable.
5. Review the first capture and any omissions. Confirm a password of 20–256 UTF-8 bytes. Save it separately. The first save creates or appends to `AI Backup.aivault` and verifies the result. Scheduling starts after the folder grants, vault key and job are saved.
6. In **Schedules**, click **Run Now** with the data unchanged. Check the verified time and reused data. Test **Restore → Open Backup…** before depending on this copy.

![Daily Codex backup with seven selected chats, four new chunks and ten reused chunks](images/ai-backup-schedules.png)

**Fixed Codex selections** keep a selected plain rollout when an identical Zstandard copy appears alongside it. AI Backup compares the decoded contents. If the two copies diverge, the job keeps only the chosen files and reports the conflict in the backup. If the original plain file disappears, a job tied to that path reports it missing. Review and recreate the selection to switch to the compressed file.

**Backup → Incremental backup** adds a single version to the same vault without creating a schedule or saving its key. Leave the box unchecked to save a separate Apple Encrypted Archive. Existing archives remain usable and are never rewritten into the vault.

## When backups run

- While running, the app checks on launch and every minute, including when its window is closed. Each overdue schedule gets one catch-up run. Opening or refreshing **Schedules** also checks for due work.
- **Enable Background Checks** requests a per-user [macOS LaunchAgent](https://developer.apple.com/documentation/servicemanagement/smappservice) through Service Management. It requests a check on load and every five minutes while logged in. Keep the app installed in a stable location. Approval and actual launch timing depend on macOS. If registration fails, keep AI Backup open. **Disable Background Checks** unregisters the helper and leaves in-app schedules in place.
- Neither mode wakes the Mac or runs while logged out. The app and helper take the same file lock before checking due times. One worker records the result before another can check the same schedule.
- **Pause** stops automatic runs. **Run Now** is available while paused. **Resume** runs once if overdue. **Remove…** deletes that schedule, its folder bookmarks and its Keychain item. Previously saved versions and other schedules remain. To change a cadence, source, selection or destination, remove the schedule and create another.
- **Forget Source** and **Clear Destination** affect manual controls. Each schedule retains the folder access granted when it was created, including the optional Claude Desktop folder. Remove the schedule to revoke that access.

## What happens on failure

| Status | What to do |
| --- | --- |
| Partial | Some chats, dependencies or messages were unavailable. Open that version in Restore and expand the capture notes. Quit the agent and run again if files were changing. |
| No readable messages | No version was saved. Check the source and any moved or deleted selections. |
| Vault unavailable or verification failed | Reconnect the drive and check the original vault. A schedule never creates a replacement. A different vault with the same password has a different key. |
| Folder access or Keychain failed | Unlock the login Keychain and reconnect the drive. Recreate the schedule if a grant is stale or the app signature changed. A first backup that succeeded before a Keychain failure can still be opened with its password. |
| Not enough space | Free space or use a new destination. The app keeps all versions and never expires old ones automatically. |

If **Remove…** cannot save the updated schedule list, the existing job and its Keychain access remain in place. Check free space and folder permissions, refresh the list and retry. If the first backup succeeded but schedule setup failed, open that version in **Restore** before creating a new schedule.

A failed run preserves the last verified result and schedules a retry in 15 minutes. A readable partial capture is a separate verified version with warnings and follows the normal cadence. A later successful run clears the failure. No chat contents are included in scheduler error messages.

## Vault format

A vault is a SQLite file. The password and a random 16-byte salt derive a 32-byte master key using PBKDF2-HMAC-SHA-256 with 600,000 iterations. The header contains the salt and a keyed verification tag. HKDF-SHA-256 separates the encryption and chunk-identifier keys.

Each run rereads and checks the selected files. Incremental storage reduces repeated writes and disk usage. Scan time and memory still depend on the full selection.

You can [send a scheduled version to another computer](migration.md#send-changes-after-the-first-copy) using **Export Changes…**. Keep schedules on the sending Mac. A delta is created manually and carries one target version. If a scheduled save on the receiving vault advances it beyond the selected base, the app refuses to merge the two histories.

- Each readable JSON Lines transcript and permitted source entry is split into fixed 256 KiB blocks. HMAC-SHA-256 identifies equal blocks within this vault. Unchanged blocks are referenced again, including matches across agents. An edit that shifts block boundaries can reduce reuse.
- AES-256-GCM seals each new block with a random nonce and authenticates its identifier. Each version also stores its own encrypted summary, manifest and ordered block references. Even a run with zero new chunks adds metadata. Reused bytes describe logical data and exclude SQLite and metadata overhead.
- An append reconstructs the snapshot, checks the authenticated blocks and manifest SHA-256 digests, and compares it with the capture before committing the SQLite transaction. New vaults are staged and published exclusively. Each version can be read directly without replaying prior versions.
- The database structure, salt, opaque IDs, object sizes, version count and file timestamps are visible. Individual authentication detects altered content on read. It cannot prove an entire vault was never rolled back or deleted. Damage to a shared block can affect every version referencing it.

The sandbox stores schedule status, source and destination paths, bookmarks, cadence and hashes of selected identities under Application Support in `AI Backup/schedules.json`. These local settings are outside the encrypted vault. The login Keychain holds a separate item per schedule containing the derived key. Whoever has that key can read all versions in that vault. Keep separate vaults for different access needs.

## Move or recover a vault

Pause all schedules using it, wait for writes to finish and copy the closed `.aivault` file. Keep a separate verified copy. Avoid concurrent writers from separate computers or live synchronization of an open SQLite database. In **Restore**, select the copied file, unlock it with its password and choose a version. The app verifies that version before displaying messages. Exported Markdown is plaintext.

Schedules and Keychain access stay on the original Mac. Create new schedules after moving the vault. The original agent and its profile are unnecessary for readable recovery. Native installation into an agent remains outside this release.
