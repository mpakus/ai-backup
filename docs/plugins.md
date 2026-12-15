# Adding a chat provider

**Proposed plugin API v1** · [Design](rubypowers/specs/2026-12-09-ai-backup-design.md) · [Implementation checklist](rubypowers/plans/2026-12-09-ai-backup.md)

A provider knows how one agent stores conversations. The host owns permissions, encryption, integrity checks, the offline reader and every write. AI Backup ships four compiled Swift modules. All four participate in [scheduled and incremental backups](schedules.md). A scheduled rescan matches a fixed selection using the candidate ID and native ID. Keep both stable across scans and distinguish divergent copies. A provider can supply an alternate selection ID only after verifying that both representations still exist and have identical decoded content. Recheck companions before capture. Preserve conflict warnings in the captured chat so they survive offline recovery. The host deduplicates transcript and source bytes after capture. The [current protocol](../Packages/BackupKit/Sources/BackupCore/Provider.swift) defines probe, discovery, capture and batch selection. Declarative installation and the native restore operations below are proposals.

![The Plugins page lists Claude Code, Codex, Cursor and Antigravity](images/ai-backup-plugins.png)

## Add a provider without compiling the app

The planned **Plugins → Add Plugin…** action would support agents that write one JSON Lines file per conversation. The proposed file below is entirely data. It cannot launch commands, access a network, load a library or specify a destination.

Save as `example-notes.aibplugin.json`.

```json
{
  "apiVersion": 1,
  "id": "org.example.notes",
  "name": "Example Notes",
  "version": "1.0.0",
  "reader": "jsonl-v1",
  "files": "sessions/*.jsonl",
  "fields": {
    "role": "speaker",
    "text": "body",
    "time": "created_at"
  },
  "roles": {
    "human": "user",
    "bot": "assistant"
  }
}
```

Create an empty test folder with `sessions/demo.jsonl` containing these two synthetic records.

```jsonl
{"speaker":"human","body":"Which project did we choose?","created_at":"2026-12-08T19:00:00Z"}
{"speaker":"bot","body":"The sample project.","created_at":"2026-12-08T19:00:02Z"}
```

1. Review the plugin ID, version, file pattern and permissions, then choose that test folder. The plugin cannot grant itself access to any folder.
2. Click **Test Plugin**. Expect one conversation named `demo` and two ordered messages, with the final answer “The sample project.”
3. Choose **Enable**, back up the test conversation and remove the plugin. Unlock the backup. Both messages must remain readable and exportable. Native installation must be unavailable.
4. Change the test file to include a third line with a missing `body`. Test again. Expect a line 3 warning, two readable messages and **Partial**. The invalid record cannot disappear silently.

These are the acceptance steps for the proposed UI. The example is self-contained and uses no real chat data.

### Rules for declarative plugins

- Require the fields shown above, except `fields.time`. IDs use lowercase dotted ASCII names, versions use three nonnegative integers and names are plain text. Reject unknown API versions, duplicate keys, unknown properties, reserved or duplicate IDs, invalid role mappings and silently changed definitions. Updates require an explicit review and confirmation.
- Permit literal subdirectories and exactly one final `*.jsonl` component. Reject absolute paths, empty components, dot segments, home expansion, recursive globs, links, special files and paths that resolve outside the selected root. Validate on open as well as at install time. Show the matching files before the first backup.
- Use the relative file stem as the profile-local identity and the basename as the display title. One file is one chat. Read UTF-8 objects in file order. Field names select top-level string values. Map speakers to `user`, `assistant`, `system` or `tool`. Parse optional timestamps as RFC 3339. Preserve input order even for equal timestamps.
- Store only the mapped display fields for declarative readers. Ignore unrelated fields. If a role, timestamp or message is malformed, report its location without logging its text. Keep valid text where possible. A file with no valid messages cannot count as a readable chat.
- Bound manifest size, file count, record size, total bytes, duration and nesting. Stop on exhaustion and report incomplete coverage. The host stores the approved definition and source bookmark locally. Never install a plugin embedded in an archive, project or agent directory.

## How the four built-in plugins work

Codex, Claude Code, Antigravity and Cursor use separate Swift modules. Cursor and Antigravity share the host’s private SQLite staging code. A compiled module shares the app’s privileges. Follow the [contributor instructions](../AGENTS.md) to register a new provider and add contract tests.

| Operation | Input | Result and limits |
| --- | --- | --- |
| `probe` | User-granted read scope and available build metadata | Profile, surface, layout fingerprint, supported capabilities or a reason such as access denied or unknown layout. No mutations. |
| `discover` | Recognized profile and optional page cursor | Chat candidates with stable source identity, project, archive state, estimated bytes and dependencies. Return pagination and warnings explicitly. |
| `capture` | Selected candidate and host snapshot reader | Stream display records, approved source entries, dependency links and omissions to the host. No direct archive or destination access. |
| `planRestore` | Verified chat, current destination facts and tested route | Ordered, reversible additions to allowlisted logical slots, prerequisites and expected results, or a structured refusal. A plan has no side effects. |
| `validateRestore` | Plan and fresh, read-only destination view | Verify identities, links and digests. Report mismatches. Only the host can apply changes or undo them. |

The proposed generic JSONL reader would implement the first three operations and decline native restore. Core reading and Markdown export already work independently of the original provider.

### Identity and compatibility

- Discovery key = provider ID + profile token + source surface + project identity + native conversation ID. Keep a separate snapshot-local UUID. Preserve parent, fork, archive and attachment relationships using snapshot references. If IDs collide across profiles or workspaces, keep them separate.
- A layout fingerprint is a versioned description of recognized file patterns, required fields and table/column shapes. Exclude titles, paths, account values and message contents. Maintain independent versions for the plugin API, provider layout and on-disk backup format.
- Merge only proven duplicates with the same identity and matching content. If one app exposes two versions of a chat, retain both with provenance. Resolve required dependencies as a group. Never add an unselected parent or sibling silently.
- Native eligibility is the intersection of a tested source and destination pair, present dependencies, matching account and project conditions, permissions, writer state and conflict checks. Archive metadata can only restrict eligibility. It cannot authorize a new operation.
- The only permitted filesystem operation in v1 is exclusive creation of a missing, approved provider file or tree. A documented provider import needs an explicit host implementation with preflight, evidence and undo. Reject arbitrary paths, SQL, scripts, shell commands, URLs and general replacement operations in plans.

### Provider-specific boundaries

| Module | Capture from a disposable fixture | First native experiment | Refuse or fall back when |
| --- | --- | --- | --- |
| `CodexProvider` | Decode active and archived `.jsonl` and `.jsonl.zst`. Retain original rollouts. Match names, subagents, forks and referenced attachments without exporting the entire state DB. | Restore an absent rollout under a fresh profile. Check the desktop project list after normal app startup, then test provider selection and an archived chat. | The index cannot be rebuilt safely, an ancestor is missing, the provider differs or only the CLI can resume. |
| `ClaudeCodeProvider` | Match Desktop Code sessions to project transcripts, child logs and referenced tool-result files. Treat missing directory mappings as unresolved. | Restore the transcript group to a compatible clean project. Test Desktop’s local session picker with the recovered ID. Check CLI resume separately where supported. | The project is ambiguous, the ID is in use, or an untested Desktop metadata edit would be needed. |
| `AntigravityProvider` | [Read App SQLite and WAL or companion logs](antigravity.md). Group by cascade ID, flag child references and exclude CLI and IDE roots. | Test recovery of a quiescent App conversation tree into an empty target. Validate project links and the final turn in the App. | The store is opaque, project mapping is unknown, a writer is active or only a CLI clone works. |
| `CursorProvider` | Distinguish IDE, Agents Window, migrated and archived chats. Reconcile transcript files and allowlisted chat records from consistent database copies. | Look for a supported, reversible single-chat import. Recreate the same project at a new location and verify workspace identity. | Recovery requires modifying a shared settings database, a sync store or an unrecognized history index. |

Use the [source notes](vendor-evidence.md) to design fixtures. For each module, include a known layout, changed layout, empty profile, duplicate IDs, inaccessible source, interrupted read and one intact conversation with a unique final message. Test with an isolated home and synthetic data. An unsupported layout is a reported finding, never an empty success.
