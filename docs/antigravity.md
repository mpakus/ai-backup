# Antigravity App backup and restore

Since version 0.2.0, AI Backup can read local conversations from the Google Antigravity **App** on macOS. This covers readable recovery and Markdown export. The app does not install a conversation into Antigravity or change its sidebar.

## Recover a conversation

1. Quit Antigravity. Open **Back Up → Antigravity → Choose Antigravity Source…** and confirm `~/.gemini/antigravity`. Select the profile containing `conversations` or `brain`. The picker can open hidden folders with **⇧⌘G**.
2. Choose a destination such as an empty folder on another drive. If you select a backup-only folder as the source, AI Backup treats it as a destination and still needs the Antigravity profile. Check the chats to keep and click **Backup**. The first user message supplies the title. The short identifier distinguishes chats that start with the same prompt.
3. Review any warnings. Set a password and save the verified file. Keep the password separately.
4. In **Restore**, open the saved file and unlock it. Check the last assistant reply. Use **Save Transcript…** for a plaintext Markdown copy.

![Backup of six synthetic Antigravity conversations](images/ai-backup-antigravity-backup.png)

## How the reader chooses a source

The reader groups the following paths by conversation UUID. It never treats the full and short transcripts as additional chats.

| File relative to the selected profile | Use |
| --- | --- |
| `conversations/<id>.db` and `.db-wal` | Copy to private staging, check SQLite integrity and the cascade identity, read ordered steps and create a standalone database snapshot containing committed WAL pages. |
| `brain/<id>/.system_generated/logs/transcript_full.jsonl` | Compare visible turns with the database. Use it for partial recovery if the database is missing or unreadable. |
| `brain/<id>/.system_generated/logs/transcript.jsonl` | Last fallback when the full log is unavailable or has no readable messages. It may truncate text. |

The App layout observed in 2.40.0 uses `trajectory_meta.cascade_id` for the filename identity. The separate trajectory ID can differ. The reader recognizes completed format-0 user and planner steps, orders them by `idx` and extracts just the visible text. The log parser reads completed explicit user and model reply records by `step_index`. It removes the surrounding user-request envelope. Tool activity, hidden reasoning and system events are excluded from the displayed transcript. **The encrypted source can still contain those records.**

When the database and chosen transcript disagree, the database supplies the readable conversation and both sources are kept with a warning. A log-only recovery is always marked partial. An unreadable or empty conversation is skipped. If files appear, disappear or change after discovery, rescan before backing up.

### Boundaries

- The database and WAL together are limited to 128 MiB per chat. Each candidate transcript is limited to 32 MiB. Discovery accepts up to 10,000 unique IDs. The [archive limits](../README.md#privacy-and-limits) also apply.
- External media, workspace files, generated artifacts and linked child histories are not collected recursively. Known references can produce capture notes. A child with its own readable store can appear separately.
- The App layout has no verified archive-state field for this reader. The archived-only filter is hidden. Project labels show the agent and short conversation ID.
- CLI and IDE profile roots, legacy `.pb` files, cloud-only histories and native resume are unsupported. Google's [CLI conversation guide](https://antigravity.google/docs/cli/conversations/) describes a separate product surface.

![Offline Restore showing the last assistant message from a synthetic Antigravity chat](images/ai-backup-antigravity-restore.png)

## Verification on December 14, 2026

- **Local discovery** ran read-only against Antigravity App 2.40.0. All 20 database IDs had companion logs. Nineteen conversations had visible messages. One had no readable turns and was reported. The comparison covered 39 user messages and 59 assistant replies. Only aggregate counts were recorded.
- **Signed GUI check** used an isolated copy of the optimized build with a separate bundle identifier and six generated databases. Each final reply existed only in a committed WAL transaction. Six chats were saved with zero skips and reopened after forgetting the source. The Markdown export contained both prompts, both replies and exactly one final marker. All 24 source files kept their original SHA-256 hashes.
- **Automated checks** cover a reopened standalone snapshot, out-of-order log records, mismatched IDs, duplicate sources, inconsistent transcripts, malformed data, symlinks, changing companions, media and child warnings, and separate product roots. See [AppTests.swift](../Packages/BackupKit/Tests/AntigravityProviderTests/AppTests.swift).

Local discovery and synthetic recovery do not establish that Antigravity can resume an imported database. A disposable, signed-in desktop test is still needed for that claim.
