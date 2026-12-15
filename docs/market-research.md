# AI chat backup and recovery tools

**December 14, 2026** · Seven alternatives to [AI Backup](../README.md), reviewed through product documentation, repositories and the Mac App Store. The feature descriptions below are publisher claims. This review did not install competing apps or verify their restore behavior.

## What is already available?

There are direct competitors. **IDrive** covers unattended cloud backup. **AI Chat Vault** focuses on moving conversations to another PC. **SessionArk** focuses on finding damage and rehearsing recovery. **Agent Sessions** is the closest Mac alternative for someone whose main goal is finding a previous answer across all four agent families.

| Product | Where it overlaps | Features worth comparing | What to check before relying on it |
| --- | --- | --- | --- |
| [IDrive AI Agents Backup](https://www.idrive.com/ai-agents-backup) · [announcement](https://blog.idrive.com/2026/11/19/introducing-idrive-ai-agents-backup/) | Commercial desktop backup to an IDrive account. Lists Claude, Cursor, Codex and Cline. | Detects local agent files, supports schedules and on-demand runs, backs up selected settings and configurations, and restores to another computer. | Antigravity is absent from the published list. Confirm OS support and whether one conversation can be restored independently of settings. |
| [AI Chat Vault](https://github.com/imperfec-t/ai-chat-vault) | Windows-oriented backup utility for Antigravity, Codex and Claude Code. | Multi-agent ZIP, checksums, restore preview, recovery ZIP for replaced files, Markdown export and Antigravity sidebar repair with undo. | Verify the current App database layout before any repair. A readable ZIP requires separate protection when stored externally. |
| [SessionArk](https://github.com/julescules/sessionark) | Codex and Claude Code backups with integrity checks. | Immutable snapshots, deduplication, SHA-256 object and manifest checks, detection of broken session references and recovery into an isolated directory. | The isolated copy still needs an independently tested path back to a working agent profile. |
| [aurora/aibackup](https://github.com/aurora/aibackup) | Cross-platform Python CLI for Claude Code, Codex CLI and other coding tools. | Windows, Linux and macOS migration, SQLite snapshots, data categories, inspection, verification, dry runs and external encryption through age or GPG. | Review which categories are selected. Support for an extension running in Cursor does not establish native Cursor chat recovery. |
| [Ectype](https://github.com/chaybits/ectype) | Local web UI and CLI covering all four agent names, including Antigravity **CLI**. | Search, redaction, transcript exports, per-session backups, restore previews, MCP integration and conversion into selected target formats. | Its documented conversion targets include Claude Code, Codex CLI, Gemini CLI and Cline CLI. Antigravity and Cursor remain read-only for conversion. |
| [Agent Sessions](https://github.com/jazzyalex/agent-sessions) | Native macOS history browser including Claude Code, Codex, Cursor and Antigravity Desktop and CLI. | Local full-text and Boolean search, file-path lookup, child-session navigation, supported terminal resume commands and quota or cost analytics. | Launching an existing session and recovering a lost source are separate tests. Try opening a saved copy after the original profile is gone. |
| [Contextify](https://apps.apple.com/us/app/contextify/id6753190666?mt=12) | Mac App Store history and project search for Claude Code and Codex CLI. | Git-aware search, worktree grouping, live session timeline, menu bar access, optional cloud sync, team search and a self-hosted server. | Determine how a deletion propagates and whether a previous version remains independently recoverable. |

## Where AI Backup can compete

A person replacing a Mac may want one encrypted file containing only selected chats, a way to see exactly what was skipped, and a way to open the file without the original agent. These are capabilities in [version 0.2.0](compatibility.md#antigravity-app-coverage). The evidence above does not establish a unique feature or a general market lead.

[Version 0.3.0](schedules.md) adds per-source schedules, verified versions, retries on failure and deduplication within an encrypted vault. Four areas remain worth exploring.

1. **Retention controls.** Estimate storage growth and preview which versions and shared blocks a retention rule would keep. Preserve the last verified copy. IDrive and SessionArk illustrate scheduling and deduplication respectively.
2. **Recovery rehearsal.** Let users run a verification later, compare two snapshots, and check the last recovered turn and missing dependencies per conversation. SessionArk provides a reference for an isolated destination.
3. **Search across unlocked backups.** Start with message text, project and date. Discard decrypted search data when the archive closes. Agent Sessions and Contextify show two approaches to retrieving prior work by file or repository.
4. **Selective native resume.** Start with a tested Claude Code or Codex route. Show what would change, refuse conflicts and support undo. Treat Antigravity App and Cursor as independent compatibility projects. AI Chat Vault and Ectype illustrate preview and conversion workflows.

A practical comparison test would use the same six synthetic chats in each applicable tool, including a WAL-only final turn, a missing attachment and a conflicting conversation ID. Disconnect the original source. Record the recovered turns, omissions, changed destination files, ability to resume after restart and whether a rollback restores the previous state.
