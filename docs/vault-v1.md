# AI Backup vault v1

This is the format read by the [Mac app and command-line reader](migration.md). It first shipped in 0.3.0. The [shared implementation](../Packages/BackupKit/Sources/BackupCore/BackupVault.swift) and [frozen test vector](../Packages/BackupKit/Tests/VaultReaderTests/Fixtures/v1.json) define compatibility. A standalone `.aibackup` uses Apple Encrypted Archive and requires a separate Mac conversion.

## On disk

The writer creates a private SQLite file with rollback journaling in DELETE mode. Copy a closed vault after writes finish. The first transfer needs a complete vault. Later transfers can use a [delta](#delta-v1). A database copied during a transaction can be incomplete.

```sql
CREATE TABLE header (body BLOB NOT NULL);
CREATE TABLE objects (id BLOB PRIMARY KEY, body BLOB NOT NULL);
CREATE TABLE versions (id BLOB PRIMARY KEY, summary BLOB NOT NULL, body BLOB NOT NULL);
```

There is exactly one header row. The three tables expose structural information, including opaque object identifiers, random version UUIDs, row counts, sizes and insertion order. Anyone with the password can read every version in the file. The version picker uses descending SQLite row ID order. Embedded timestamps describe capture time.

## Password and keys

1. Use the password's exact UTF-8 bytes without a terminator or Unicode normalization. The app accepts 20–256 bytes. The command-line prompt reads a single line.
2. Split the 48-byte header into a 16-byte random salt and a 32-byte tag. Derive a 32-byte master key using PBKDF2-HMAC-SHA-256, that salt and 600,000 iterations.
3. Verify the tag with HMAC-SHA-256 under the master key. The input is the UTF-8 bytes of `AI Backup vault v1` followed immediately by the raw salt.
4. Derive two 32-byte keys using HKDF-SHA-256 with the master key as input key material and no explicit salt. Use UTF-8 `encrypt` as the info for the encryption key and `dedup` for the object identifier key.

All encrypted fields below use AES-256-GCM with the encryption key. Each stored value concatenates a fresh 12-byte nonce, ciphertext and 16-byte authentication tag. The associated data is supplied separately.

| Field | Plaintext | Associated data |
| --- | --- | --- |
| `objects.body` | A single block of up to 262,144 bytes | Raw 32-byte object ID |
| `versions.summary` | UTF-8 JSON encoding of `VaultVersion` | Seven UTF-8 bytes spelling `summary` |
| `versions.body` | UTF-8 JSON containing `manifest` and `paths` | The 36 bytes of `versions.id` |

The object ID is HMAC-SHA-256 of the plaintext block using the identifier key. Each entry starts on a fresh block boundary. A final block can be short. Identical blocks within one vault reuse the same encrypted object. Empty entries have no block IDs.

## Index and validation

- `versions.id` is the uppercase hyphenated UUID in UTF-8 stored as a BLOB. Compare it to the UUID inside the decrypted summary and the one inside the decrypted manifest. Reject a mismatch.
- The summary contains `id`, `createdAt`, `providers`, `chats`, `partial`, `newChunks`, `reusedChunks` and `reusedBytes`. Counts describe the original append. They are informational.
- JSON dates use seconds, including fractional seconds, from 2001-01-01 00:00:00 UTC. Swift `Data` fields in JSON are standard base64 strings. JSON object key order is insignificant.
- The index's `manifest` is the exact encoded manifest bytes in base64. The `paths` dictionary maps each payload path to an ordered array of base64 object IDs. Each version has its own full index.
- The [manifest](../Packages/BackupKit/Sources/BackupCore/Manifest.swift) contains `version` equal to 1, snapshot identity, capture date, ordered chats, skipped items and warnings. Each chat names a transcript and any saved source entries. The payload descriptors contain `path`, byte `size` and base64 `sha256`. Check each digest against the original reconstructed bytes before parsing.
- Transcript paths use `chats/<lowercase-uuid>/messages.jsonl`. Each UTF-8 line encodes a role and text followed by LF. Source paths use `chats/<lowercase-uuid>/source/<lowercase-uuid>`. Source display names, original project paths and titles never determine an export path.
- Verify each block's authentication tag and keyed ID, join it in the exact listed order and verify each payload descriptor. Reject unknown paths, missing or extra payloads, repeated chat IDs, empty chat lists and empty transcripts. Preserve turn order, Unicode, repeated messages, archive flags, links and omission notes.

The v1 writer limits each version to 20,000 entries including the manifest, 16 MiB of manifest bytes, 768 MiB of source bytes and 256 MiB of encoded transcripts plus manifest. The earlier capture step also limits readable message text to 128 MiB. The vault reader bounds reconstructed data at 1 GiB and individual SQLite values at 32 MiB.

Authentication checks the records used to open a version. Deleting or rolling back the entire vault can remove history. Damage to a shared object can affect multiple versions. Keep a separate verified copy.

## Compatibility fixture

[VaultV1Tests.swift](../Packages/BackupKit/Tests/VaultReaderTests/VaultV1Tests.swift) recreates a temporary database from synthetic encrypted records captured with the 0.3.0 Mac writer. It checks both versions, independent message and source hashes and the original file bytes after reading. Preserve these records when changing writers. Add a separate vector for any incompatible format.

## Delta v1

[VaultDelta.swift](../Packages/BackupKit/Sources/BackupCore/VaultDelta.swift) transfers one later version between copies of a single vault. Vault v1 stays unchanged. An `.aidelta` contains the following bytes in order.

| Part | Encoding |
| --- | --- |
| Format | Eight ASCII bytes `AIDELTA1` |
| Header length | Big-endian UInt32, 29 bytes through 56 MiB |
| Header | AES-256-GCM sealed JSON under the vault encryption key, using the eight format bytes as associated data. Nonce and tag layout match v1. |
| Payload | Encrypted object bodies concatenated in inventory order, without padding or trailing bytes |

The header’s `vault` is SHA-256 of the 48-byte vault header. The `base` UUID and `baseDigest` bind the exact sealed base index. The `summary` and `index` contain the complete original sealed target records. Authentication covers the target bytes directly, including its UUID inside the summary. The ordered `objects` array contains an `id`, ciphertext `length` and SHA-256 `digest` of each sealed object. JSON binary fields use base64. The format marker, size and repeated ciphertext may be observable. The default filename reveals abbreviated version IDs. No separate password is stored.

The sender verifies both versions in insertion order, then computes the distinct target block IDs absent from the base. Objects from intermediate versions are included if the base lacks them. A metadata-only update has an empty inventory. The sender stages, syncs, reopens and verifies the file before publishing it exclusively.

The receiver checks the base and reconstructs the target from the inventory and base blocks before inserting anything. It rejects duplicate, extra and missing objects, mismatched lengths, broken authentication, diverging history and unexpected SQLite triggers. One `BEGIN IMMEDIATE` transaction serializes writers. The receiver verifies the inserted target again from SQLite before commit. An identical existing target must still verify. A different target with the same ID is a conflict. No version is deleted.

The [frozen delta vector](../Packages/BackupKit/Tests/VaultReaderTests/Fixtures/delta-v1.json) is a JSON base64 string produced by the Mac writer from the two v1 fixture versions. Its decoded SHA-256 is `ddf77161ea5ccbd945a82cb004195bbaaf902b97546a2a6f6c8f1ebfc03ee47e`. The [reader test](../Packages/BackupKit/Tests/VaultReaderTests/ReaderCommandTests.swift) removes the later version and its unique object, applies the delta twice and compares both snapshots after deleting the delta.
