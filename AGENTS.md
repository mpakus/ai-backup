# Working on AI Backup

Always use the **RTK** and **Ponytail** skills to write and improve code. Prefix terminal commands with `rtk`. Use `rtk proxy` for unfiltered output or unsupported commands. Keep changes focused, preserve existing work and add a regression test for new behavior.

AI Backup is a sandboxed SwiftUI macOS app. It captures selected local conversations from Claude Code, Codex, Cursor and Antigravity App into encrypted, verified archives. It supports standalone archives and [versioned vaults with opt-in schedules](docs/schedules.md). Restore opens both offline and exports Markdown. Native write-back is future work. See the [product overview and screenshots](README.md) and [compatibility record](docs/compatibility.md).

## Project map

- `App/` contains the SwiftUI views, `BackupModel`, the provider registry, sandbox folder permissions, About window and version metadata.
- `Packages/BackupKit/Sources/BackupCore/` owns the provider contract, safe file reader, SQLite staging, selection limits, archive writer and reader, vault storage, schedule rules, manifest and Markdown export.
- `Packages/BackupKit/Sources/VaultReader/` provides offline recovery. The [vault v1 format](docs/vault-v1.md) is shared with macOS. Keep the synthetic encrypted test vectors in `Tests/VaultReaderTests/Fixtures` stable and rerun compatibility tests on each supported OS. [Migration guide](docs/migration.md)
- `BackupCore/VaultDelta.swift` implements [encrypted transfers](docs/vault-v1.md#delta-v1). Export on Mac, apply on Mac or Linux. Verify the exact base and all target objects, serialize imports with scheduled writers and keep retries idempotent. Never use the last save’s new-chunk count to decide which blocks to send.
- `App/Schedules.swift` owns the locked job store, bookmarks and Keychain lifecycle. The GUI and the optional `Services/org.aibackup.schedule.plist` runner share one due-work check. Keep both packaging paths in sync.
- Each built-in provider has a separate Swift target with matching tests under `Packages/BackupKit/Tests/`. The Plugins screen lists compiled providers. User-installed definitions are still a [proposal](docs/plugins.md).
- `project.yml` generates `AIBackup.xcodeproj`. For a new provider, update both package manifests, the XcodeGen dependencies, the picker, model, plugin list, tests and docs together. Regenerate with `rtk proxy xcodegen generate`.
- `docs/images/` holds the [backup](docs/images/ai-backup-backup.png), [restore](docs/images/ai-backup-restore.png), [schedules](docs/images/ai-backup-schedules.png) and [plugin](docs/images/ai-backup-plugins.png) screenshots. Use synthetic data and the real app views when refreshing them.

## Data and recovery rules

1. Treat source profiles as read-only. Route reads through `SnapshotReader` under a user-selected scope. Recheck identities and companions between selection and capture. Never follow a transcript path into arbitrary files.
2. Stage SQLite and its write-ahead log in private temporary storage. Open only the staged database for provider reads. The application-owned vault uses a separate transactional SQLite connection. Keep per-chat data separate from shared settings and authentication state.
3. Use generated fixtures and temporary directories. Never commit a real profile, chat, bookmark, password, exported transcript or test archive. Keep diagnostics free of private chat text.
4. Preserve one outcome per selection. Explain skips, truncated recovery and conflicting sources before saving and after reopening. Never publish an empty or unverified archive. Keep exclusive destination creation and cancellation checks intact.
5. Test offline recovery after disconnecting the source. Claim native resume only after a clean target can continue the correct conversation and retain the next turn after restart.
6. Verify every reused vault block before committing a version. Never recreate a missing vault on a scheduled run, silently widen a fixed selection or delete versions when removing a schedule. Avoid registering real background services during tests.

## Local checks and releases

```sh
rtk proxy sh Scripts/test.sh --configuration release
rtk proxy sh Scripts/build-app.sh release
rtk proxy sh Scripts/schedule-smoke.sh
rtk proxy codesign --verify --strict "dist/AI Backup.app"
```

The schedule smoke test uses a dedicated sandbox and creates and removes a synthetic Keychain item. Use full Xcode for `AIBackupUITests`. With Command Line Tools, run the package suite and exercise the signed app in a disposable profile. Verify the Backup button, folder grants, selection, partial results, wrong-password retry, offline restore and source hashes. Report which checks actually ran.

For a release, update both version fields in `App/Info.plist`, run the optimized build, unpack the versioned ZIP in a temporary folder, verify its signature and compare its app to the build. Update the README download link, [checklist](docs/rubypowers/plans/2026-12-09-ai-backup.md) and evidence for the affected provider. Preserve older downloads. The local build uses ad hoc signing.
