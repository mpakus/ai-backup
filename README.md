# AI Backup

Save selected **Claude Code, Codex, Cursor and Google Antigravity** conversations in a password-encrypted file on your Mac or an external drive. Open the file offline to read a reply, recover a decision or export a chat as Markdown. No AI account or running agent is required to read a backup.

**[Download AI Backup 0.5.2 for Apple Silicon](dist/AI-Backup-0.5.2-macOS-arm64.zip)** · macOS 14 or later · [Checksum and test results](docs/compatibility.md#release-verification-for-052) · [Similar apps](docs/market-research.md)

**[Cross-platform migration](#cross-platform-migration)** · Move encrypted chats from a Mac to another Mac or a Linux computer. Recover them offline, then [send later changes](#send-later-changes) without copying the whole vault again.

Unzip the download and open **AI Backup.app**. This preview is ad hoc signed for local testing. Apple has not notarized it.

![Back Up showing five of eight synthetic Codex chats selected, with both Schedule and Backup enabled](docs/images/ai-backup-backup.png)

**New in 0.5.2** · Codex keeps checked chats when an identical compressed copy appears. Conflicting copies get a warning that stays with the backup. Claude Code now checks linked files against the scan, and Restore tells you how to open a delta file.

## What you can recover

| Select this agent | Choose this source folder | What the reader supports |
| --- | --- | --- |
| **Antigravity** | `~/.gemini/antigravity` | Local Google Antigravity App conversations. Includes committed SQLite changes and falls back to readable transcripts. [Format and limits](docs/antigravity.md) |
| **Claude Code** | `~/.claude/projects` or `~/.claude` | Project transcripts and linked files. The optional `claude-code-sessions` folder adds Desktop titles and archive status. |
| **Codex** | `~/.codex` or your `CODEX_HOME` | Active and archived rollouts, including Zstandard-compressed files. Follow parent and fork links when both chats are present. |
| **Cursor** | `~/Library/Application Support/Cursor` or its `User` folder | Ordered chat text in recognized legacy SQLite stores, including committed write-ahead log entries. |

**Restore** opens a readable copy inside AI Backup and leaves the original agent’s profile untouched. Reinstalling chats into the agent, resuming them there, Grok Build’s newer desktop store and cloud-only conversations remain outside this release.

## Make a backup

1. Quit the agent to keep its files stable. In **Back Up**, select the agent and click **Choose Source** for that agent. Press **⇧⌘G** in the macOS picker to enter a hidden path from the table.
2. Click **Choose Destination…** and select an empty folder or a folder containing older backups. You can also choose the destination when saving. The app remembers it for this agent during the current session.
3. Review what is checked. The first scan selects all chats. Search narrows the list and shows how many selected chats are hidden. Click **Select Only Shown** to back up just the results. Rescanning preserves your selection.
4. Click **Backup** at the top right. It becomes available once the scan finishes with at least one chat selected. Review skipped chats and warnings. Leave **Incremental backup** off for a standalone `.aibackup` file.
5. Enter and confirm a password of 20–256 UTF-8 bytes, then save. Wait for verification and use **Show in Finder** to locate it. Keep the password separately and a copy of the file on another device.

**If Backup is disabled**, check the source and select at least one chat. For Codex and Antigravity, an empty folder or one containing only `.aibackup`, `.aivault` or `.aidelta` files becomes the destination. Connect the folder that contains your chats next. If an earlier version remembered an empty Codex folder with read-only access, use **Choose Destination…** to grant permission to save there.

**If the review says Partial**, read the warnings before saving. Rescan after closing Claude Code if a linked file changed. If Codex shows two copies, review both and select both to keep each history. Chats with only blank messages cannot be recovered as readable text.

## Scheduled and incremental backups

- **One-time incremental save** · Click **Backup**, check **Incremental backup** and save. Each save adds a dated version to `AI Backup.aivault` in the destination folder. Use the same password for every agent sharing that vault.
- **Automatic saves** · Choose the source and destination, review the selected chats and click **Schedule…**. Choose hourly, every six hours, daily or weekly. When all chats are selected, you can include new chats in future scans. Confirm the password to save and verify the first version now. Repeat for each agent.
- **Run and review** · Open **Schedules** to see the last verified version, new and reused chunks, partial results, errors and next run. Use **Run Now**, **Pause**, **Resume** or **Remove…**. Removing a schedule leaves the vault intact.

![A daily Codex schedule showing seven selected chats, four new chunks and ten reused chunks](docs/images/ai-backup-schedules.png)

Keep the app running for automatic checks. **Enable Background Checks** optionally registers a macOS helper for use after quitting while logged in. If macOS requires approval, follow the link to System Settings. Missed runs catch up once. Review [scheduling, Keychain access and troubleshooting](docs/schedules.md) before relying on unattended backups.

Each run rescans the source. Unchanged data is stored once per vault, and each version has its own index. Versions accumulate until you start a separate vault. Keep an independent copy on another drive because several versions can share the same data.

## Read a backup

Choose **Restore → Open Backup…**, select a `.aibackup` or `.aivault` file and enter its password. For a vault, click **Open** next to the agent and date you want in the [version list](docs/images/ai-backup-versions.png). Pick a conversation from the left and check the last reply. Expand **Partial backup** or **Capture notes** for omissions. **Save Transcript…** creates a plaintext Markdown file that anyone with file access can read.

![Restore showing the recovered trail map conversation and its last reply, using synthetic data](docs/images/ai-backup-restore.png)

## Cross-platform migration

Start on a Mac. You can read conversations from all four agents on the destination computer without installing the agents there. Migration leaves agent profiles untouched. To give another agent context, export a Markdown transcript and review it before sharing. AI Backup cannot resume the original session inside an agent.

| From your Mac to | What to copy | How to recover |
| --- | --- | --- |
| **Another Mac** | A standalone `.aibackup` or an encrypted `.aivault` | In AI Backup, choose **Restore → Open Backup…**, unlock the file and open the version you want. |
| **Linux** | An encrypted `.aivault`. Convert a standalone `.aibackup` on the Mac first. | [Use the Linux reader](#recover-on-linux) to verify the vault and export Markdown offline. |

Linux supports recovery and applying updates. [Tests covered Ubuntu 24.04](docs/compatibility.md#migration-and-recovery-in-040) on ARM64 and emulated x86-64. Windows recovery remains unverified.

### Move a backup to another computer

**To keep the entire version history**, [pause schedules and copy the closed vault](docs/schedules.md#move-or-recover-a-vault). Use its existing password on the destination.

**To move one version or convert a standalone backup for Linux**, create a separate vault on the Mac.

1. In **Restore → Open Backup…**, unlock the backup and open the version you want. Click **Prepare Migration…**.
2. Review the chat count, size and omissions. The export includes **every chat in that version** and its saved source files. To move fewer chats, make a smaller backup first.
3. Set a migration password and save to a fresh folder. Once verification finishes, copy the closed `AI Backup.aivault` file to the other computer. Keep the password separate. Schedules and Keychain access stay on the source Mac.
4. On the destination, check the final reply and any capture notes before deleting the originals.

### Recover on Linux

The Linux reader ships as source. Follow the [build instructions](docs/migration.md#on-linux) before going offline. With `vault-reader` and the copied vault in a private folder, run these commands there. Enter the vault password when prompted.

```sh
./vault-reader list "AI Backup.aivault"
./vault-reader verify "AI Backup.aivault" --all
./vault-reader export "AI Backup.aivault" --latest --output recovered
```

The export creates a new `recovered` folder containing **plaintext Markdown** and, for partial backups, `Capture notes.md`. To recover an older version, replace `--latest` with `--version` followed by the ID from `list`.

### Send later changes

Delta transfers are manual and one-way. Keep a **separate copy of the same vault** on each computer. On the source Mac, save later incremental or scheduled backups to the folder containing the vault you copied. Running **Prepare Migration…** again creates a new key, even if you reuse the password.

1. Find the receiver’s latest version ID in **Restore** or with `vault-reader list`.
2. On the source Mac, unlock the vault and choose **Export Changes…**. Set **Base** to the receiver’s latest version and **Send** to the version you want to transfer. Review the size and omissions, then save and copy the encrypted `.aidelta` file.
3. On the receiving Mac, unlock the matching `.aivault`, choose **Apply Changes…**, select the delta and click **Apply to Vault…**. On Linux, [use the reader’s apply command](docs/migration.md#apply-on-linux). Verify both versions after applying the update.

For example, if the receiver has Monday’s version, you can send Wednesday’s changes directly. The receiver keeps Monday and gains Wednesday. Tuesday stays on the source Mac. A delta needs its exact base. If that base is missing, [recover from a full copy](docs/migration.md#when-the-base-is-missing-or-different).

![Export Changes comparing two verified Codex versions and showing the transfer size, new data and reused data](docs/images/ai-backup-changes.png)

In a [100-chat test](docs/compatibility.md#delta-transfers-in-050), editing one chat produced a 195 KB transfer for a 7 MB vault. Savings depend on how many blocks change.

## Privacy and limits

- A standalone `.aibackup` is an Apple Encrypted Archive with a versioned JSON manifest, JSON Lines messages, and provider-specific source files. The app uses the scrypt password profile with HKDF-SHA-256, AES-CTR, HMAC-SHA-256 and LZFSE compression. It decrypts and verifies each new file before publishing it.
- A `.aivault` stores AES-256-GCM encrypted chunks, version summaries and indexes in SQLite. Scheduled backups keep a derived vault key in your login Keychain. Keep the password separately for recovery on another Mac. [Format and privacy limits](docs/schedules.md#vault-format)
- Cursor and Antigravity use private temporary SQLite copies. If the app quits unexpectedly, the next launch checks for abandoned copies marked by this version. [Cleanup limits](docs/compatibility.md#release-verification-for-052)
- A selected source file can contain sensitive content beyond the visible messages, including code, tool output and embedded context. The app does not upload backups. Your choice of a synced destination can place a copy in your cloud account.
- A backup can hold up to 768 MiB of source files and 128 MiB of readable text. Per-provider and encoded-size limits also apply. Split large selections if the app reports a limit.
- Test recovery before deleting originals. There is no password reset. The archive format is provisional during this preview.

## Build and test

Open `AIBackup.xcodeproj` and run the `AIBackup` scheme, or run these commands from the project root on macOS.

```sh
rtk proxy sh Scripts/test.sh --configuration release
rtk proxy sh Scripts/build-app.sh release
rtk proxy sh Scripts/verify-release.sh
rtk proxy sh Scripts/schedule-smoke.sh
rtk proxy open "dist/AI Backup.app"
```

The optional schedule smoke test runs after the build in a disposable signed sandbox. It creates and removes a synthetic Keychain item and runs two workers without registering a background service.

The release script keeps the optimized app and the latest release ZIP in `dist/`. Older ZIPs remain in Git history. Swift Package Manager fetches [Zstandard 1.6.0](https://github.com/meta/zstd/releases/tag/v1.6.0) for Codex. The app includes the decoder and its [license](App/Resources/Zstandard-LICENSE.txt). Running the XCUITest target requires full Xcode.

## Project documentation

- [Contributor instructions](AGENTS.md) · [Built-in plugins](docs/images/ai-backup-plugins.png) · [Plugin guide](docs/plugins.md) · [Implementation checklist](docs/rubypowers/plans/2026-12-09-ai-backup.md)
- [Migration guide](docs/migration.md) · [Migration and delta backup checklist](docs/rubypowers/plans/2026-12-14-cross-platform-migration-and-delta-backups.md) · [Vault v1 format](docs/vault-v1.md) · [Portable reader source](Packages/BackupKit/Sources/VaultReader)
- [Compatibility and verification](docs/compatibility.md) · [Antigravity App](docs/antigravity.md) · [Cursor and Grok Build](docs/cursor-investigation.md) · [Claude recovery](docs/claude-recovery-test.md)
- [Product design](docs/rubypowers/specs/2026-12-09-ai-backup-design.md) · [Vendor evidence](docs/vendor-evidence.md) · [Market research](docs/market-research.md)

[Renat “MpaK” Ibragimov · aomega.co · Made in Austin ☆ Texas](https://aomega.co/)
