# AI Backup

Save selected **Claude Code, Codex, Cursor and Google Antigravity** conversations in a password-encrypted file on your Mac or an external drive. Open the file offline to read a reply, recover a decision or export a chat as Markdown. No AI account or running agent is required to read a backup.

**[Download AI Backup 0.5.1 for Apple Silicon](dist/AI-Backup-0.5.1-macOS-arm64.zip)** · macOS 14 or later · [Recovery tests](docs/compatibility.md) · [Similar apps](docs/market-research.md)

**Delta backups** · [Send encrypted changes](docs/migration.md#send-changes-after-the-first-copy) from a Mac to a second Mac or Linux computer. In a [100-chat test](docs/compatibility.md#delta-transfers-in-050), one edit took 195 KB to transfer instead of a 7 MB vault. The size depends on how many blocks change.

Unzip the download and open **AI Backup.app**. This preview is ad hoc signed for local testing. Apple has not notarized it.

![The Back Up screen with Antigravity selected, six synthetic chats checked and the Schedule and Backup buttons enabled](docs/images/ai-backup-backup.png)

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

**If you selected an empty folder as the Codex or Antigravity source**, the app uses it as the destination. Connect the folder that contains your chats next. If an earlier version remembered an empty Codex folder with read-only access, use **Choose Destination…** to grant permission to save there.

## Scheduled and incremental backups

- **One-time incremental save** · Click **Backup**, check **Incremental backup** and save. Each save adds a dated version to `AI Backup.aivault` in the destination folder. Use the same password for every agent sharing that vault.
- **Automatic saves** · Choose the source and destination, review the selected chats and click **Schedule…**. Choose hourly, every six hours, daily or weekly. When all chats are selected, you can include new chats in future scans. Confirm the password to save and verify the first version now. Repeat for each agent.
- **Run and review** · Open **Schedules** to see the last verified version, new and reused chunks, partial results, errors and next run. Use **Run Now**, **Pause**, **Resume** or **Remove…**. Removing a schedule leaves the vault intact.

![A daily Antigravity schedule after an unchanged backup reused all 12 chunks for six synthetic chats](docs/images/ai-backup-schedules.png)

Keep the app running for automatic checks. **Enable Background Checks** optionally registers a macOS helper for use after quitting while logged in. If macOS requires approval, follow the link to System Settings. Missed runs catch up once. Review [scheduling, Keychain access and troubleshooting](docs/schedules.md) before relying on unattended backups.

Each run rescans the source. Unchanged data is stored once per vault, and each version has its own index. Versions accumulate until you start a separate vault. Keep an independent copy on another drive because several versions can share the same data.

## Read a backup

Choose **Restore → Open Backup…**, select a `.aibackup` or `.aivault` file and enter its password. For a vault, click **Open** next to the agent and date you want. Pick a conversation from the left and check the last reply. Expand **Partial backup** or **Capture notes** for omissions. **Save Transcript…** creates a plaintext Markdown file that anyone with file access can read.

![Restore showing the recovered trail map conversation and its last reply, using synthetic data](docs/images/ai-backup-restore.png)

## Move a backup to another computer

1. In **Restore**, open a backup or a specific vault version. Click **Prepare Migration…**.
2. Review the agents, chat count, estimated size and omissions. The copy includes **every chat in the opened version** and its saved source files. Highlighting a chat only changes the transcript view.
3. Confirm a separate password and choose a fresh folder. After verification, copy `AI Backup.aivault` to the destination. Previous versions, schedules and Keychain access stay behind.
4. On a Mac, open the copy in **Restore**. On Linux, follow the [reader build and recovery guide](docs/migration.md). Test recovery before deleting any originals.

### Send later changes

Keep the exported vault on the source Mac. Save later **incremental backups** to its folder with its password. Running **Prepare Migration…** again starts a new vault with a different key.

1. In **Restore**, unlock the sender’s vault. In the version list, choose **Export Changes…**. Pick the target and the latest version on the receiver as the base.
2. Review the size and omissions, save the encrypted `.aidelta` file and copy it to the receiver. It requires the matching vault.
3. On a Mac, unlock the receiver’s vault and choose **Apply Changes…**. On Linux, [use the reader’s apply command](docs/migration.md#apply-on-linux). Open both versions to verify recovery.

Delta transfers are manual and one-way. The receiver keeps its earlier versions. Windows remains unverified. [Migration and delta backup checklist](docs/rubypowers/plans/2026-12-14-cross-platform-migration-and-delta-backups.md)

## Privacy and limits

- A standalone `.aibackup` is an Apple Encrypted Archive with a versioned JSON manifest, JSON Lines messages, and provider-specific source files. The app uses the scrypt password profile with HKDF-SHA-256, AES-CTR, HMAC-SHA-256 and LZFSE compression. It decrypts and verifies each new file before publishing it.
- A `.aivault` stores AES-256-GCM encrypted chunks, version summaries and indexes in SQLite. Scheduled backups keep a derived vault key in your login Keychain. Keep the password separately for recovery on another Mac. [Format and privacy limits](docs/schedules.md#vault-format)
- A selected source file can contain sensitive content beyond the visible messages, including code, tool output and embedded context. The app does not upload backups. Your choice of a synced destination can place a copy in your cloud account.
- A backup can hold up to 768 MiB of source files and 128 MiB of readable text. Per-provider and encoded-size limits also apply. Split large selections if the app reports a limit.
- Test recovery before deleting originals. There is no password reset. The archive format is provisional during this preview.

## Build and test

Open `AIBackup.xcodeproj` and run the `AIBackup` scheme, or run these commands from the project root on macOS.

```sh
rtk proxy sh Scripts/test.sh --configuration release
rtk proxy sh Scripts/build-app.sh release
rtk proxy sh Scripts/schedule-smoke.sh
rtk proxy open "dist/AI Backup.app"
```

The optional schedule smoke test runs after the build in a disposable signed sandbox. It creates and removes a synthetic Keychain item and runs two workers without registering a background service.

The release script builds the optimized app and a versioned ZIP in `dist/`. Swift Package Manager fetches [Zstandard 1.6.0](https://github.com/meta/zstd/releases/tag/v1.6.0) for Codex. The app includes the decoder and its [license](App/Resources/Zstandard-LICENSE.txt). Running the XCUITest target requires full Xcode.

## Project documentation

- [Contributor instructions](AGENTS.md) · [Plugin guide](docs/plugins.md) · [Implementation checklist](docs/rubypowers/plans/2026-12-09-ai-backup.md)
- [Migration guide](docs/migration.md) · [Vault v1 format](docs/vault-v1.md) · [Portable reader source](Packages/BackupKit/Sources/VaultReader)
- [Compatibility and verification](docs/compatibility.md) · [Antigravity App](docs/antigravity.md) · [Cursor and Grok Build](docs/cursor-investigation.md) · [Claude recovery](docs/claude-recovery-test.md)
- [Product design](docs/rubypowers/specs/2026-12-09-ai-backup-design.md) · [Vendor evidence](docs/vendor-evidence.md) · [Market research](docs/market-research.md)

[Renat “MpaK” Ibragimov · aomega.co · Made in Austin ☆ Texas](https://aomega.co/)
