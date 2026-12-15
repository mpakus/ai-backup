# Synthetic Cursor fixtures

`legacy-base.sql` uses the table and column names observed in Cursor 3.24.18. All identifiers, text and JSON payload shapes are synthetic. `legacy-wal.sql` appends a late turn and updates its conversation order in one transaction. Tests disable automatic checkpointing and hold the writer open during the copy. The resulting fixture has a database and WAL, with no SHM sidecar or transcript JSONL files.

| Case | Expected result for a future reader |
| --- | --- |
| `fixture-chat` | Preserve archived status and its workspace ID. Project messages in order `prompt-z`, `answer-m`, `final-turn`. The last text is `WAL-only final turn · café`. |
| Before the late turn | The same legacy chat ends at `answer-m`. When equivalent divergent versions are found on different surfaces, keep both with their origin. This baseline is a legacy snapshot. It carries no assumptions about the Grok Build daemon schema. |
| `fixture-unlinked-child` | Report the unmatched subagent header as a coverage gap. |
| `fixture.settings` and `fixture.unrelated` | Exclude both sentinel values from recovered chat payloads. |

Run the fixture checks from the repository root with `rtk proxy sh Scripts/test.sh --filter HistoryTests`. The checks validate fixture ingredients. Actual Cursor extraction and native restore need their own tests.
