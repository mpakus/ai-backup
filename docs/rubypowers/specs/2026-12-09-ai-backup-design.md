# AI Backup for macOS

**Design proposal · December 9, 2026** · [Overview](../../../README.md) · [Evidence](../../vendor-evidence.md) · [Plugins](../../plugins.md) · [Checklist](../plans/2026-12-09-ai-backup.md)

A developer should be able to back up several agents before replacing a Mac, then recover a single chat without losing anything created since the backup. The app should show the last saved message and whether the conversation can continue in its original desktop app.

## Decisions

| User direction | Consequence |
| --- | --- |
| “macOS desktop UI first” | Ship a self-contained Mac app. Every essential action is available without a shell or a separately installed CLI. |
| “Resume in the original app when possible, with readable recovery as a fallback” | Always save a readable copy for supported chats. Only offer native restore for a tested combination of app, layout and destination. |
| “Codex, Claude Code, Antigravity and Cursor” | Test all four desktop surfaces in the first release. CLI support alone does not meet this requirement. |
| “As plugins” so “someone can add their own” | Use one provider contract for all four. Accept a user-installed JSONL reader through the UI and document how to contribute a more complex provider. |

**Recommended defaults** · Local, manual, full snapshots. One encrypted file per run. Scheduling and incremental storage are opt-in as of 0.3.0. No account, telemetry, online service or automatic deletion. A user can copy the file to an external drive. Warn if the only copy is on the source disk. Cloud-only conversations, cross-agent conversions, repo files, worktree reconstruction and complete app settings are outside this first release.

## What counts as recovered?

| Result shown in the app | Evidence needed |
| --- | --- |
| **Readable** | Open the recovered conversation offline without the provider installed. Check ordered user and assistant text, the final saved turn and the list of any missing items. |
| **Native restore available** | A matching route passed the clean-profile test below and this destination passed preflight. This describes an option before the user confirms changes. |
| **Restored · open to confirm** | The app installed and rechecked the planned files or received a supported import receipt. It has not observed a successful new turn. |
| **Partial** | Some requested data was busy, missing, undecodable or unsupported. Identify affected chats and what can still be read. Show a retry action. |
| **Blocked** | Integrity failed, the source is unrecognized, or a requested write would be unsafe. Explain the cause and leave existing data intact. A destination problem still permits verified offline reading. |

Keep **archive integrity**, **coverage** and **native eligibility** separate. An archive can pass every checksum and contain only 19 of 20 selected chats. Never label that backup complete. A missing optional attachment affects coverage. A missing required native dependency also disables native restore for that chat.

## The desktop workflow

Use a standard Mac window with **Back Up**, **Restore** and **Plugins** in the sidebar. Use native lists, checkboxes, folder pickers, progress and confirmation sheets. Long operations run off the main thread. The first screen should be useful before the user grants file access.

1. **Connect sources.** Show four provider rows with expected locations and **Choose Folder**. Explain how to reveal hidden folders. Distinguish access needed, unsupported layout, busy, confirmed empty and ready. Let the user connect more than one profile and revoke access. Give each a local label.
2. **Choose chats.** Show provider → project → conversation, including archived chats. Search by title or filter by date. Default to all recognized local chats in connected profiles. Show estimated size, excluded categories and unresolved dependencies before backup. Cross-chat dependencies require a visible choice to include them or accept reduced recovery.
3. **Back up.** Choose a new file and confirm a strong password. Explain that there is no reset and recommend saving it separately. Show capture and verification progress, then per-provider counts for selected, complete, partial and skipped chats. Show readability separately. Allow retry into a new snapshot. Never replace yesterday’s backup.
4. **Restore.** Open the file on this or another Mac and unlock it. Verify before showing content. Browse projects and chats without an installed agent. Show a read-only transcript, date, source version, related chats and omissions. Display inline text as inert text. Never load remote images, follow links, run tools or submit a prompt automatically.
5. **Choose an outcome.** Offer **Restore to [app]** when supported, **Read Here** and **Save Transcript…**. Explain a disabled option in place. Export selected conversations as UTF-8 Markdown into a new private folder, with a plaintext warning. A user moving to a different project can select its folder. Block native restore when that mapping has not been tested.
6. **Confirm native changes.** Show exact destination, version, project, conflicts and files or records to add. Make the user quit all relevant writers and confirm. Recheck after confirmation. Finish with **Show in Finder**, app-specific reopening instructions and **Undo** while the changes are still reversible.

### Example of a restore preview

> **Checkout migration** · Cursor · 38 messages · Last saved Dec 8, 4:10 PM
>
> You can read all 38 messages. One screenshot was outside the chat folder and was skipped.
>
> **Restore to Cursor** is unavailable. This version uses a different workspace index. Your current chats will stay untouched.
>
> **Read Here** &nbsp; **Save Transcript…**

An unrecognized provider or a disabled third-party plugin must never make a verified readable backup unusable. Users can restore from the file picker on first launch, before connecting any sources.

## What the Mac inspection changed

Read-only observations on one Mac on December 9, 2026. Only installation metadata, file patterns, sizes, CLI help and base SQLite table names were checked. No message rows, transcript bodies or credentials were read. These are leads for the [vendor tests](../../vendor-evidence.md). They do not establish completeness or a supported version range.

| Provider | Observed on this Mac | First implementation decision |
| --- | --- | --- |
| Codex · CLI 0.166.0 | Both `~/.codex/sessions` and `archived_sessions` have plain and Zstandard-compressed rollouts. Compressed files predominate. The state database has thread, project, relationship and attachment tables. | Scan both trees and both suffixes. Preserve original bytes, resolve known dependencies and reconcile names with the index. Treat the desktop version separately from the CLI. |
| Claude Code · CLI 2.1.236, Claude.app 18.35363.2 | `~/.claude/projects/` has project JSONL, subagents and tool-result directories. `~/Library/Application Support/Claude/claude-code-sessions/` has JSON files. The local CLI help lacks `--desktop`. | Match Desktop Code metadata to transcripts by proven IDs. Do not count ordinary Claude chats or Cowork. Test desktop discovery independently of CLI flags. |
| Antigravity App 2.39.0 | `~/.gemini/antigravity/conversations/` has per-conversation `.db` files with WAL and SHM siblings. `brain/<id>/.system_generated/logs/` has `transcript.jsonl` and `transcript_full.jsonl`. | Compare both logs against the app and database in a test profile. Pick one authoritative message sequence. Preserve stable database snapshots and selected related files only for recognized layouts. |
| Cursor 3.24.18 | Global and workspace `state.vscdb` files have `ItemTable`, `cursorDiskKV` and `composerHeaders`. An `AgentStores` index has file metadata. No matching project transcript files were found. | Probe both the IDE and Agents Window. A missing transcript directory cannot establish zero chats. Avoid treating a sync index as conversation content or copying a whole settings database. |

## Architecture

Use **SwiftUI** for the app, a local Swift package for the backup engine and provider implementations, system SQLite for consistent reads, CryptoKit for SHA-256 and [Apple Archive](https://developer.apple.com/documentation/applearchive/) for the encrypted file. Bundle a pinned [Zstandard decoder](https://github.com/meta/zstd) in the app for Codex. Choose the minimum macOS target after a signed sandbox test on the intended Macs. This stack favors native folder access and a small distribution. The archive reader will initially require macOS.

| Approach | Benefit | Cost or reason to decline |
| --- | --- | --- |
| **Per-chat original data plus a readable copy** | Keeps native recovery possible and lets a user read the chat years later | Requires provider-specific tests and more space. Recommended. |
| Mirror each entire profile | Easy to prototype | Risks copying credentials and overwriting unrelated projects. A coherent database copy still may not reopen a chat. |
| Save exports only | Easy to read, index and inspect | Loses provider IDs, relationships and state needed for native resume. Useful for fallback. |

The app owns selection, permissions and confirmation. The engine owns all file access, staging, archive verification and recovery writes. [Providers](../../plugins.md) identify chats, decode formats and describe eligible restore operations. A provider never publishes an archive or chooses an unrestricted destination.

### Capturing a stable snapshot

- Use [user-selected folders and security-scoped bookmarks](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) in the App Sandbox. Request the smallest useful folders, keep source access read-only during backup, balance security scopes and re-prompt on stale grants. Ask separately for native write access. Never require Full Disk Access as a default.
- Freeze the selected identities, source file identities and requested scope at confirmation. Check that complete, partial and skipped counts add up to the number selected. Report replaced, missing and inaccessible sources against the original selection. If discovery failed or pagination stopped early, mark coverage unknown and require a partial result even when every known chat was copied.
- Prefer a documented read-only interface when available locally and compatible with the sandbox. Never start an agent to find data. Require quiescent writers for related stores. Recheck file identity, size and modification time around capture and compare the dependency list before and after. Retry once on change. Mark unstable groups busy.
- Open SQLite sources read-only. Use the [online backup API](https://www.sqlite.org/backup.html) with bounded waits and `PRAGMA quick_check` on the private copy. Include committed [WAL changes](https://www.sqlite.org/wal.html). Never use `immutable=1` on live sources, force a checkpoint, remove sidecars or assume multiple snapshots share a transaction. If safe read-only access is unavailable, ask for the app to close or skip the affected group.
- Extract only allowlisted chat data from shared databases. Destroy private working copies on completion, cancellation or next startup after a crash. Exclude auth files, cookies, keys, hooks, MCP configuration, extension state, arbitrary linked files and browser recordings. Treat transcript text and tool output as sensitive even after filtering.
- Stream large records with explicit size limits. Preserve event order and unknown records in permitted source data. Record missing attachments, external tool outputs, unsupported event types and truncation. Never count a raw-only salvage as readable recovery.

### Archive version 1

Use a fresh `.aibackup` file for each standalone save. Inside an Apple Encrypted Archive use a standard Apple Archive stream. Use the platform [scrypt password profile](https://developer.apple.com/documentation/applearchive/archiveencryptioncontext/setpassword%28_%3A%29) with authenticated encryption. Keep all meaningful metadata inside, including titles, paths, provider IDs and hashes. Do not put private metadata in the outer header or a sidecar. No homegrown cryptography or passwords in logs.

| Encrypted entry | Contents |
| --- | --- |
| `manifest.json` | Format version, random snapshot ID, creation time in UTC, app version, selected scope, per-source status, failures, omissions, chat records and a payload inventory. List each payload exactly once with its opaque name, role, size and SHA-256 digest. The encrypted stream authenticates the single manifest, which excludes itself from the inventory. |
| `chats/<uuid>/messages.jsonl` | Ordered UTF-8 display records with speaker, text, optional timestamp, event kind and attachment references. Preserve code, Unicode and tool boundaries. This is the permanent offline reader format. |
| `chats/<uuid>/source/<uuid>` | Allowed source bytes, consistent per-chat database snapshots or a bounded set of typed rows. Descriptors carry logical names and source layout versions. |
| `chats/<uuid>/attachments/<uuid>` | Checked, in-scope attachments. Report every unresolved reference. |

Each chat record stores the provider and plugin version, source build, layout fingerprint, profile token, project hint, native ID, archive state, optional parent or fork link, display metadata, recovery limits and entry references. The archive UUID is independent of the provider ID. Retain distinct copies when histories diverge. Never use a title, embedded absolute path or native ID as a filesystem destination.

Stage with owner-only permissions on a protected local volume. Preflight temporary and final disk space. Write a new encrypted sibling file, close it, reopen and verify authentication through end of stream, all sizes, hashes, references and counts. Publish with an exclusive same-volume rename only after success. A partial capture requires an explicit **Save Partial Backup** decision and a durable omissions report. If no selected chat can be read, produce a failure report with no successful backup.

### Incremental vault and automatic capture

Version 0.3.0 adds an optional [encrypted SQLite vault](../../schedules.md#vault-format). Manual incremental saves and scheduled runs use the same manifest, provider scope and offline reader. Each version holds an independent index and references authenticated blocks shared within its vault. The first scheduled save requires review. Later runs record readable partial versions with visible warnings, and leave history untouched on an empty or failed capture.

The app owns cadence, scoped bookmarks and Keychain access. A bundled, opt-in per-user LaunchAgent uses the same due-work check as the GUI. Jobs persist the provider and either a set of hashed chat identities or explicit permission to include future chats. A locked job store serializes checks between processes. Existing archives remain standalone.

### Restore and undo

1. Treat every archive as hostile. Accept only a supported format, unique canonical relative names and regular entries with bounded sizes and counts. Reject traversal, links, special files, case and Unicode collisions, duplicate IDs, unknown required fields, undeclared payloads and truncated streams. Enforce limits before allocating or extracting. Verify the whole archive in private staging before exposing any content.
2. Resolve the target from current user grants, never from the archive. Check the installed build, source and destination schema, workspace identity, required companions, active writers, free space and current plugin. Reparse the actual native payload against the tested schema. Match embedded IDs, paths, permissions and every dependency to the proposed destination and plan. Reject unknown active fields, external references and mismatched identities for native use. Keep verified inert messages readable. A moved project requires explicit mapping and a tested route. Never rewrite historical message text.
3. Compare identity and content. Skip an identical chat. Preserve both versions in the reader if an ID has different content. Block conflicting writes, including partial group collisions. A different project or account must never inherit a chat silently.
4. In the first version, allow only tested, reversible additions to missing paths or a documented import with an equally safe undo. Never replace or patch a shared live database. Record a durable per-group journal with target identity, expected hashes and progress before mutation. Use exclusive creation and same-volume staging. Revalidate each target just before writing.
5. On interruption, resume recovery of the journal before offering new writes. Roll back only additions still matching the recorded identities and hashes. Preserve anything changed by the user or provider, explain manual recovery and keep the source backup intact. Do not claim a multi-file transaction is atomic. Disable undo once a new turn or another change would be lost.

### Evidence required for native resume

In disposable macOS profiles, create a unique two-turn chat, a linked child or attachment and an unrelated control chat. Back up, transfer only the encrypted file to a clean profile, sign in separately if required, map the project and restore. Confirm that sync or an existing local cache did not supply the chat. In the **original desktop interface**, verify the old text, project, expected identity and links, add a harmless turn, quit and reopen. The new turn and control chat must survive. Exercise conflict, interruption and undo on separate copies.

Record the exact app builds, layout fingerprints, platform, account and path conditions, test result and fallback reason. Revoke native eligibility on a changed layout or untested build. If a cloud service prevents proving local recovery, show readable recovery only. No plugin has passed this test yet.

## Feasibility checks performed during planning

- A temporary synthetic Apple Archive encrypted with macOS `aea` profile 5 round-tripped byte for byte. A wrong password, a flipped byte and a truncated file were rejected. This checks the system tools. Swift integration, sandbox behavior and hostile archive handling still need tests.
- A synthetic SQLite database contained a committed turn solely in its write-ahead log. A base-only read missed it. The read-only online backup included it and passed `quick_check`. Cross-file consistency still requires provider-specific checks.
