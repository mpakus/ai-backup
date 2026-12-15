# Cross-platform migration and delta backups — implementation plan

**Goal** · Move Claude Code, Codex, Cursor and Antigravity App history to another computer, read it offline, then transfer only the changes needed for a later recovery point.

**Architecture** · Keep the existing encrypted `.aivault` as the independent recovery file. First prove a portable reader against Mac-generated vaults. Then add a verified, one-way delta from a known base to a selected version. Optimize source reads separately so a cache miss never blocks recovery.

**Stack** · Swift, Swift Package Manager, SQLite and the existing vault v1 format. Keep Apple Archive, SwiftUI, sandbox bookmarks, Keychain and scheduling in the Mac app.

**Status** · December 14, 2026. The 0.5.2 preview supports migration and one-way delta transfer from macOS to macOS and Linux. Windows validation and milestones 4–5 remain open. [User guide](../../migration.md) · [Delta evidence](../../compatibility.md#delta-transfers-in-050) · [Main checklist](2026-12-09-ai-backup.md)

[Migration copy](#1-freeze-the-format-and-make-a-safe-migration-copy) · [Portable reader](#2-read-the-same-vault-on-windows-and-linux) · [Delta transfer](#3-transfer-one-delta-from-a-known-base) · [Faster capture](#4-reduce-source-reads-on-scheduled-backups) · [Native resume](#5-extend-migration-directions-and-prove-resume)

---

## The first user journey

1. On a Mac, back up the chats to move. In Restore, select that version. Choose **Prepare Migration** and save an encrypted vault locally. Copy the closed file to a removable drive. The preview shows the agent, chat count, source bytes, omitted items and required space.
2. On the destination, unlock a local copy using the password alone. Check the last reply, inspect any omissions and export the version as Markdown. The original Mac and agent can be offline.
3. Save later incremental versions in that same migration vault on the Mac. In its version list, choose **Export Changes** and select the version already on the destination. Show the base date, target date, new payload bytes, reused bytes and omissions.
4. On the destination, choose **Apply Changes**. Verify the proposed result before publishing it. Open either version after removing the transfer drive.

All four steps work in the Mac preview. Linux can receive the vault and apply the delta using the command line. The first non-Mac interface is a small command-line recovery tool. Linux was validated first because local Docker runners were available. Windows still requires a clean runner. A native desktop UI on those platforms can follow once the format works. Windows and Linux capture, migration in the reverse direction and native agent resume each require their own evidence.

**Scope choices** · Start with one source computer per migration vault, offline file transfer and no automatic deletions. Anyone with the vault password can read its entire history. Keep unrelated chats and agents in separate vaults when the audience differs. Cross-agent handoff can use an explicitly exported transcript. Importing one agent's internal state into another agent, two-way sync, cloud hosting and transferring credentials or schedules are outside this plan.

## What 0.3.0 already solves

| Layer | Current implementation | Planned change |
| --- | --- | --- |
| Storage | [BackupVault.swift](../../../Packages/BackupKit/Sources/BackupCore/BackupVault.swift) splits entries into 256 KiB blocks and reuses matching keyed IDs. Each version has a full index. | Keep v1 readable. Measure new objects, metadata and transfer bytes separately. |
| Transfer | Moving a closed vault copies its entire history. A standalone `.aibackup` uses Apple Archive. | Offer an isolated migration vault and a smaller `.aidelta` update for a verified base. Convert older archives on a Mac. |
| Capture | [BackupSchedule.swift](../../../Packages/BackupKit/Sources/BackupCore/BackupSchedule.swift) discovers and captures the selection again each time. | Reuse unchanged captures only when all dependencies can be validated. |
| Recovery | [RestoreView.swift](../../../App/RestoreView.swift) reads a selected version and exports Markdown on macOS. | Verify the same version on another OS before adding native installation routes. |

On December 14, 2026, the existing vault and scheduling checks passed 12 tests across six suites. Repeat captures of unchanged fixtures for all four agents wrote **zero new payload chunks**. That result measures storage reuse. It says nothing about bytes read from the source or bytes transferred to another computer.

## Delivery order

| Milestone | Deliverable | Depends on | Release evidence |
| --- | --- | --- | --- |
| 1 | Vault v1 compatibility fixtures and Mac export | Existing 0.3.0 reader | Original and exported versions recover the same approved data offline. |
| 2 | Windows and Linux vault reader | 1 | Clean machines read the Mac fixtures with a password alone. |
| 3 | One-way delta export and apply | 1 for development, 2 for full multi-platform release | A base plus one delta reproduces the target on each tested OS. |
| 4 | Faster scheduled capture | 1, independent of 2 and 3 | A safe cache hit reduces source reads and matches a full capture. |
| 5 | Reverse migration and native resume trials | 2 and a verified source layout per OS | Publish results separately by agent, direction, OS and build. |

Keep milestone 2 open until a clean Windows run passes. The Mac and Linux users can already migrate by copying one closed vault.

## 1. Freeze the format and make a safe migration copy

**Files** · [BackupKit manifest](../../../Packages/BackupKit/Package.swift), [Manifest.swift](../../../Packages/BackupKit/Sources/BackupCore/Manifest.swift), [VaultTests.swift](../../../Packages/BackupKit/Tests/BackupCoreTests/VaultTests.swift), [BackupModel.swift](../../../App/BackupModel.swift), [RestoreView.swift](../../../App/RestoreView.swift). [Vault v1 reference](../../vault-v1.md) · [Migration tests](../../../Packages/BackupKit/Tests/BackupCoreTests/MigrationTests.swift).

- [x] Document the v1 tables, salt and key check, password bytes, key derivation, authenticated contexts, nonce and tag layout, UUID encoding, JSON dates, binary fields and size limits from the writer. Record which fields are visible without a password.
- [x] Generate a synthetic fixture with the 0.3.0 writer before extracting shared code. Include all four provider IDs, two versions, Unicode, repeated text, a fork, an archived chat, a partial capture and a changed final reply. Keep a fixed test vector and expected message and source hashes. Exclude real profiles, credentials and bookmarks.
- [x] Add a failing test for exporting one version of a mixed vault. Check that the new file has a fresh key and exactly the approved chats. A marker unique to another version must be absent from all decoded entries. Preserve skipped items and warnings relevant to the export.
- [x] In Restore, open a verified `.aibackup` or vault version, review the scope and write a fresh vault through `BackupVault.create`. Start with one complete approved snapshot. For a narrower scope, require a new selected backup until metadata, embedded source files and parent relationships can be filtered safely.
- [x] For continuing updates, keep this migration vault on the source Mac and use it as the destination of future incremental saves. Copy it once to the receiving computer. A fresh export has a new key and starts a new migration.
- [x] Stage the copy privately, reopen it, compare the verified result and publish under a new name. Cancel, run out of space and collide with an existing filename. In every case preserve the original and any previous destination.

**Exit check** · Disconnect the source, open the copied file in a fresh Mac profile, inspect both complete and partial examples and compare the expected hashes. No agent installation, saved job or source Keychain is required.

## 2. Read the same vault on Windows and Linux

**Files** · [BackupKit package](../../../Packages/BackupKit/Package.swift), [VaultReader](../../../Packages/BackupKit/Sources/VaultReader), [reader tests](../../../Packages/BackupKit/Tests/VaultReaderTests). The non-Mac target compiles the shared vault reader and models from BackupCore, links SQLite and Swift Crypto, and excludes the Mac-only archive and provider sources.

- [x] Compile only the reader and shared models on Linux ARM64 and x64. Use Swift Crypto and CryptoExtras in place of the Apple-only cryptography imports.
- [ ] Confirm SQLite linkage, cryptography dependencies and native path handling on a clean Windows x64 runner.
- [x] Test the fixed vectors before selecting a portable cryptography backend. Require byte-identical password processing, key checks, block IDs and authenticated decryption. Use maintained libraries. Stop and record a design decision if a dependency cannot reproduce v1. Never silently change the format.
- [x] Implement read-only history, verification and Markdown export. Prompt for the password without echo. Never accept passwords in command arguments or print chat text by default. Show damaged summaries and partial versions separately.
- [x] Verify the Linux CLI offline with no agent profiles, including partial versions, wrong passwords, damaged records, private exports, path traversal, symlinks and output collisions.
- [ ] Repeat on Windows. Treat stored paths and titles as data. Generate unique safe export names under a chosen folder. Reject traversal, symlinks, junctions, reserved device names and collisions caused by case or Unicode normalization. Preserve message content and source bytes across path and newline conventions.
- [ ] Exercise the commands below on Windows with no vendor apps, accounts or network. Record the toolchain, OS build and hashes in `docs/compatibility.md`. Package only the combinations that pass.

```sh
rtk proxy vault-reader list fixture.aivault
rtk proxy vault-reader verify fixture.aivault --all
rtk proxy vault-reader export fixture.aivault --latest --output recovered
```

**Exit check** · The listing matches the fixture's versions, providers, counts and partial flags. Verification matches every message and source digest. An incorrect password, unsupported version or damaged selected object produces an error and no plaintext output. An intact unrelated version remains accessible.

## 3. Transfer one delta from a known base

**Files** · [VaultDelta.swift](../../../Packages/BackupKit/Sources/BackupCore/VaultDelta.swift), [VaultDeltaTests.swift](../../../Packages/BackupKit/Tests/BackupCoreTests/VaultDeltaTests.swift), [VaultDatabase.swift](../../../Packages/BackupKit/Sources/BackupCore/VaultDatabase.swift), the recovery executable, [BackupModel.swift](../../../App/BackupModel.swift) and [RestoreView.swift](../../../App/RestoreView.swift).

**Contract** · Choose a verified base B that both machines have and a later target T from the same vault. For an unchanged target, offer to skip the transfer or send just the metadata needed to preserve that recovery point. The delta carries T's entire sealed summary and index plus the unique encrypted objects referenced by T but absent from B. A delta needs its base. After application each version opens directly from the destination vault.

```text
B references                  A B C
T references                  A B D D
Objects to transfer           D once
Objects to delete             none
Result                        B and T both readable
```

Compare the unique object IDs referenced by each version. An object present elsewhere in the sender's vault may be missing from the receiver. This matters when skipping intermediate versions or when older content returns.

- [x] Begin with a failing set-difference test. Add cases for no change, reordered blocks, a repeated block, an insertion near the start of a file and an object found only in an intermediate snapshot.
- [x] Define a versioned, authenticated delta envelope. Bind the vault identity, base ID and encrypted index digest, the full sealed target records, object inventory and lengths. Reuse the vault's sealed objects and separate the delta authentication context. Verify the [format and fixed vector](../../vault-v1.md#delta-v1) on both platforms.
- [x] Validate the base and target in a consistent read transaction. Write the delta to a temporary sibling, verify it and publish exclusively. Exclude SQLite journals, local transfer paths, Keychain data and passwords.
- [x] On import, check identity, format, authentication, size limits and the exact base before writing. Reject extra, missing, duplicate or malformed objects. Verify reused objects as well as the transferred ones.
- [x] Apply under one exclusive writer transaction. Resolve all target references and verify the complete snapshot with the existing manifest checks before commit. Cancel or roll back on any error. Check for a previously applied identical target first. Verify it and return success without writing another version. If the destination has advanced beyond the chosen base to a different target, or a target ID conflicts, require a separate copy and user review.
- [x] Missing base, different vault or damaged shared data must offer a new full transfer. Retain the previous good copy. A missing chat in T does not erase B. Preserve skipped items, warnings and known omissions from the snapshot. The current format does not record deliberate exclusions separately.
- [x] Test B → T directly after skipping two intermediate versions. Remove the delta and source afterward. Compare the restored target with a full transfer, including warnings, metadata, source bytes and transcript order. Verify B again.
- [x] Test interruption before commit, disk full, wrong password, swapped base, changed envelope, truncated payload, duplicate import and concurrent scheduled appends. Record the before and after version IDs and hashes. A failed import must publish no target.

- [ ] Repeat the import on Windows after milestone 2 passes there. Test new source layouts for explicit exclusion reasons before labeling an absent chat as deliberately excluded.

**Preview verification** · See [measured transfers and failure tests](../../compatibility.md#delta-transfers-in-050). The Mac release suite includes the object comparison, malformed inventory tests, interrupted transaction and concurrent append. Both Linux architectures also test a frozen Mac delta against the original v1 fixture.

## 4. Reduce source reads on scheduled backups

**Files** · [SnapshotReader.swift](../../../Packages/BackupKit/Sources/BackupCore/SnapshotReader.swift), [BackupSchedule.swift](../../../Packages/BackupKit/Sources/BackupCore/BackupSchedule.swift), [Selection.swift](../../../Packages/BackupKit/Sources/BackupCore/Selection.swift), [Schedules.swift](../../../App/Schedules.swift) and the four provider targets and fixture suites in [BackupKit](../../../Packages/BackupKit).

- [ ] Measure source bytes read, vault bytes read, new object bytes, index bytes, elapsed time and peak memory for a cold run, an unchanged run and a one-chat edit. Include discovery in the measurement.
- [ ] Start with a fixed Claude Code selection. Persist an encrypted, disposable checkpoint per schedule and source after a verified commit. Bind it to the provider and parser version, root identity, selection, stable chat IDs, dependency fingerprints and previous verified version.
- [ ] Detect changes during discovery as well as capture. If any identity, permission, layout, dependency or checkpoint is uncertain, perform normal capture. Never use a timestamp alone. Changing the selected scope invalidates cached membership.
- [ ] Revalidate identities before publishing. Retain the previous good version on a failed run. Mark inaccessible or missing selections as partial where other chats are readable. Never present cached text as a fresh capture of a missing file.
- [ ] Prove parity with a full capture for each provider before enabling the optimization there. Compare meaningful fields and payload hashes, ignoring generated snapshot and chat UUIDs. Continue verifying referenced vault objects on every save.

| Provider | Invalidate cached results when these change | Required regression |
| --- | --- | --- |
| Claude Code | Transcript, subagents, tool results or optional Desktop metadata | Only a companion file changes. The next version reflects the change. |
| Codex | Rollout, compression, active or archived path, title index or fork relationships | A moved session does not widen a fixed selection. A title-only change survives recovery. |
| Cursor | Legacy database, WAL, workspace metadata or schema | A committed WAL-only turn is captured. A changed shared database triggers a fresh staged read. |
| Antigravity App | Conversation database, WAL, transcript logs or fallback choice | A new WAL turn or disagreement with a log is surfaced even if the other source is unchanged. |

**Exit check** · On a 100-chat synthetic file-based profile with one changed chat, read fewer source payload bytes than a forced full capture and produce the same recovered content. Report actual measurements per provider. Keep full reads for layouts without a reliable change signal.

## 5. Extend migration directions and prove resume

- [ ] In `docs/compatibility.md`, track source OS, destination OS, agent and build, tested fixture, last verified turn, omissions, export result and native resume result. Record macOS → Windows and macOS → Linux separately for every provider.
- [ ] For the reverse routes, inventory real layouts using disposable profiles on Windows and Linux. Add bounded platform-specific source readers and read-only fixture tests before exposing backup on that OS. Prove the resulting vault on macOS with the source disconnected.
- [ ] Pilot native resume with Claude Code because [the existing experiment](../../claude-recovery-test.md) covers a controlled CLI profile. Require explicit project remapping, a dry run, conflict detection, an undo path and the [clean-profile acceptance record](2026-12-09-ai-backup.md#clean-profile-acceptance-record). Test Codex, Cursor and Antigravity independently.
- [ ] Preserve readable recovery on every unsupported route. A successful native trial requires the correct history, a new turn surviving restart and an unchanged unrelated chat. A CLI result cannot qualify the desktop app.

## Verification and release

Run the current Mac checks below after each implementation milestone. The build must precede the sandbox smoke test. Record exact suite counts and distinguish local fixture results from clean Windows and Linux runs.

```sh
rtk proxy sh Scripts/test.sh --configuration release
rtk proxy sh Scripts/build-app.sh release
rtk proxy sh Scripts/schedule-smoke.sh
rtk proxy codesign --verify --strict "dist/AI Backup.app"
```

- [x] Reopen a 0.3.0 vault in the new app. Use the earlier Mac reader to compare the GUI migration copy with the original four-chat fixture, including source bytes and warnings.
- [x] Run 74 Mac tests in 12 suites, the signed sandbox smoke test and six Linux reader tests per architecture. Verify the 0.4.0 arm64 app and ZIP signatures after extraction, compare their contents and retain the older downloads.
- [ ] Repeat standalone conversion with an archive generated by the original 0.3.0 app. The current conversion test uses a freshly generated standalone archive. Keep conversion and delta import opt-in.
- [x] Publish an example migration, recovery instructions for a lost base and a measured comparison of full transfer, unchanged transfer and one-chat edits. Report metadata overhead separately. A small change can still make a delta larger than a full copy.
- [x] Update `README.md`, `docs/schedules.md`, `docs/compatibility.md` and the main checklist only for proven capabilities. Package tested binaries, verify extracted artifacts and leave old downloads available.
- [x] Verify the optimized Mac 0.5.0 preview and its extracted ZIP, run the 84 Mac tests, seven Linux tests per architecture and the signed smoke test. Distribute the Linux reader as source.
- [x] In 0.5.2, verify that selecting a delta directly explains how to open the receiving vault and that a delta-only folder is a valid destination. Recheck migration and transfer in the [signed sandbox](../../compatibility.md#release-verification-for-052).
